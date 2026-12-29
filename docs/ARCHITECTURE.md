# SamNet-WG Architecture

Two programs manage the same WireGuard server: `samnet.sh` (terminal menu and command line) and the API (used by the Web UI). Neither needs the other to change a peer. They share their data and one lock.

## Components

### On the host
- **`/opt/samnet/samnet.sh`**: menu, command line, installer. `/usr/local/bin/samnet` links to it.
- **`wg-quick@wg0`**: brings up WireGuard at boot from `/etc/wireguard/wg0.conf`.
- **`/etc/samnet/firewall.sh up|down`**: loads the NAT, forward and port rules. `wg-quick` and `samnet-firewall.service` call it.
- **`samnet-wg-sync.service`**: loads `wg0.conf` into WireGuard again when the API asks for it.
- **`/etc/cron.d/samnet-wg`**: every 5 minutes, deletes expired peers and applies data limits, and once a night writes the daily backup if you turned it on. This also works without the API.

### In Docker
- **API** (`samnet-wg-api`, Go): login, peers, limits, expiry, statistics, dynamic DNS, backup download. It is installed with and without the Web UI.
    - Listens on `127.0.0.1:8766`.
    - Uses the host network and `NET_ADMIN`, and runs as root, because it changes `wg0`.
    - Mounts only `/var/lib/samnet-wg`, `/etc/wireguard` and `/opt/samnet/clients`.
- **Web UI** (`samnet-wg-ui`, optional): React app served by nginx on port 80, or 80 and 443 with HTTPS. nginx passes `/api/` and `/health/` to the API.

## Shared state

| What | Where |
|------|-------|
| Peers, settings, users, usage, audit log | `/var/lib/samnet-wg/samnet.db` (SQLite) |
| Peers that may connect | `/etc/wireguard/wg0.conf` |
| Client configs | `/opt/samnet/clients/<name>.conf` |
| Lock | `/etc/wireguard/.samnet.lock` |

Rules that both programs follow:
- Every change to peers holds the lock from reading to saving.
- `wg0.conf` is changed by public key, one peer block at a time. Peers that you added by hand stay as they are. The new file replaces the old one in one step.
- A peer is in `wg0.conf` and on the live interface only while it is enabled.

## What happens when you add a peer
1.  Take the lock and choose a free address in the VPN subnet.
2.  Create the keys. Write the database, the client config and `wg0.conf`.
3.  Load the change into WireGuard. Connected peers stay connected.

If the API cannot change the live interface, it writes `/etc/wireguard/.reload_trigger`, and `samnet-wg-sync.service` loads `wg0.conf`.

`samnet reconcile` compares database, client files and `wg0.conf`, and repairs differences.

## Usage and limits
- Usage is the traffic of a peer since it was created or since its usage was reset. It survives reboots.
- A monthly limit starts again from 0 on the 1st of each month (UTC). The finished month goes to the usage history.
- A peer over its limit is taken off WireGuard. Raising or removing the limit, or resetting the usage, lets it connect again. A peer that you disabled yourself stays disabled.
- Expired peers are deleted. Their usage stays in the history for 90 days.

## Split tunnel
`client_routes` in the database says what a client sends through the VPN. Empty means everything. Otherwise it is a list of networks; the word `vpn` stands for the VPN subnet and follows it when it changes. It only fills `AllowedIPs` in the client config, so the device needs the new config after a change. It is not an access rule: the server does not stop a client that changes its own config.

## Security
- Only the Web UI is reachable from other computers. The API is not.
- `/health/live` and `/health/ready` are public. `/metrics` and `/health/sync` need an admin login or a local caller.
- The API can change WireGuard, its database and the client configs. It gets no other folders of the host, but it is a root process with `NET_ADMIN`: protect the Web UI login accordingly.
- Private keys in the database are encrypted with `/var/lib/samnet-wg/master.key`.
- Logins and changes to peers are written to the audit log (`samnet` → Security & Access → Audit Log).
