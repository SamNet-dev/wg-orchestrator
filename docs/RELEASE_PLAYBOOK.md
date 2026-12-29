# SamNet-WG Release Playbook

Run these before a release. Write down results only for what you ran.

## 1. Automatic tests

| What | Command | Needs |
|------|---------|-------|
| `samnet.sh` | `tests/run.sh` | Docker |
| One part, for example backup | `tests/run.sh backup` | Docker |
| API | `cd services/api && go vet ./... && go test ./...` | Go (version in `go.mod`) |
| Web UI | `cd services/ui && npm ci && npm test && npm run build` | Node.js |
| Request load on a running API | `tests/stress/api_load.sh 1000` | An installed test server |

`tests/run.sh` runs each `tests/shell/<name>_test.sh` in its own container without network. It changes nothing on your computer. systemd and Docker are replaced by stand-ins there, so these tests do not cover boot, real containers or real traffic. Step 2 does.

## 2. By hand, on a throwaway virtual machine

Once on a Debian-based system and once on one from the RHEL family:

1.  **Install** with the one-line command and `--zero-touch`. The exit code is 0.
2.  **Connect** a client from outside. It opens a website.
3.  **Run the install again.** Peers, settings and password stay.
4.  **Reboot.** The client connects again, and a new SSH connection works.
5.  **Web UI**: turn it on, log in, add a peer, see it in `samnet peer list`.
6.  **Update** from the previous release with `samnet --update`. Old peers still connect.
7.  **Backup** here, **restore** on a second fresh machine. The peers are there.
8.  **Uninstall.** Other containers and other WireGuard interfaces still run.

## 3. Release

1.  Set the version in `samnet.sh` (`SAMNET_VERSION`), `services/api` (`backupVersion`) and the README (banner and badge).
2.  Tag the commit.
