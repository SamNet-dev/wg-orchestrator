# Operations Guide

## 🔄 Upgrading

```bash
sudo samnet backup
sudo samnet --update
```

Your settings, peers and passwords stay. If you installed from a git clone:

```bash
git pull
sudo ./samnet.sh --install
```

`--install` on an installed server is a repair: it only fills in what is missing.

---

## 💾 Backup & Restore

```bash
sudo samnet backup                  # /root/samnet-backups/, or: sudo samnet backup FOLDER
sudo samnet restore FILE            # add --yes to skip the question
```

In the menu: Peer Management → Maintenance.

```bash
sudo samnet backup --auto on        # every night at 02:23, keeps the last 7
sudo samnet backup --auto on 30     # keeps the last 30
sudo samnet backup --auto off
```

Daily backups are named `auto-*`. Only these are deleted when they get old. They are on the same disk as the server, so copy one to another computer from time to time.

A backup holds the server keys, `wg0.conf`, the database, `master.key`, all client configs and the ports you opened. **It contains every private key.** Only root can read the file; copy it to another computer and keep it safe.

What a restore does:
1.  It checks the whole file first. A damaged file changes nothing.
2.  It saves the current state in `/root/samnet-backups/before-restore-*`.
3.  It stops the API and WireGuard, puts the files in place and starts them again. VPN clients are disconnected for that time.
4.  If a step fails, it puts the old state back and says so.

### Move to a new server
1.  Install SamNet-WG on the new server.
2.  Copy the backup file there and run `sudo samnet restore FILE`.
3.  Clients connect to the address in their config. If you use a hostname, point it to the new server. If you use an IP address, the clients need a new config.

The address, firewall mode, API and Web UI settings of the new server stay as they are; they are not taken from the backup.

---

## 🗑️ Uninstalling

```bash
sudo samnet --uninstall
```

It offers a backup, then asks you to type `UNINSTALL`. It removes:
*   the VPN: `wg0`, its config and the server keys
*   the containers and images of SamNet-WG, its units, cron file and firewall rules
*   `/opt/samnet` (only the files of SamNet-WG) and `/var/lib/samnet-wg`

It keeps installed packages (Docker, WireGuard), other containers, other WireGuard interfaces and the backups in `/root/samnet-backups`. If SamNet-WG took over a `wg0.conf` that you had made by hand, the original file comes back.

---

## 🚨 Troubleshooting

Start here: `sudo samnet --status`, then Observability → Health Check, then Advanced Tools → Troubleshooter.

### A client does not connect ("Handshake" not completing)
*   The VPN port (UDP 51820 by default) must be open in the firewall of your provider and forwarded by your router.
*   `Endpoint` in the client config must be the public address of the server.
*   `sudo samnet peer list` shows if the peer is `DISABLED` or `OVER LIMIT`.

### A client connects, but has no internet
*   `sysctl net.ipv4.ip_forward` must print 1.
*   Load the rules again: `sudo systemctl restart samnet-firewall`.

### Web UI unreachable
*   Check the containers: `docker ps`. `samnet-wg-ui` is there only if you turned on the Web UI.
*   Check who uses the port: `sudo ss -tlnp | grep ':80 '`.
*   Check the API: `curl http://127.0.0.1:8766/health/ready`.
*   Rebuild both: `sudo samnet --rebuild`.

### Web UI password lost, or account locked
*   `sudo samnet --reset-password`

### Logs
*   `journalctl -u wg-quick@wg0`
*   `docker logs samnet-wg-api` and `docker logs samnet-wg-ui`
