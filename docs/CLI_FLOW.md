# Menu and Command Line

Start the menu with `sudo samnet`. Mark a line with `↑` `↓` and press `Enter`, or press the key in brackets. `B` or `Esc` goes back, `Q` quits. It needs a terminal; scripts use the [commands](#commands).

## Main menu
```text
[1] Status Dashboard     WireGuard, API and who is online
[2] Install / Repair     Automatic or guided install, repair
[3] Peer Management      Create, limit, disable, QR codes, backup
[4] Security & Access    Firewall ports and rules, audit log
[5] Observability        Live traffic, health check, logs
[6] Advanced Tools       Diagnostics, DDNS, Web UI settings
[7] Docs / About         Version and file locations
[8] Uninstall            Remove SamNet-WG, with a backup first
[9] Client Guide         Set up phones and computers

[P] Command palette   [?] Help   [Q] Quit
```

## Peer Management
```text
[1] Add Permanent Peer   [6] Set Data Limit    [R] Rename Peer
[2] Add Temporary Peer   [7] Remove Peer       [D] Enable/Disable
[3] Add Bulk Peers       [8] Bulk Remove       [K] Rotate Keys
[4] List Peers           [9] Show QR Code      [M] Maintenance (backup, restore)
[5] View Usage                                 [B] Back
```

**List Peers** opens a page per peer: QR code, config, expiry, VPN traffic, data limit, disable, rename, new keys, delete.

Keys in every list of peers:

| Key | What it does |
|:---|:---|
| `↑` `↓`, `Enter` | Mark a peer, open it |
| A number, `Enter` | Open that peer. Bulk Remove also takes `1 4 7`, `2-9` and `all` |
| `Space` | Mark several (Bulk Remove) |
| `/` and text, `Enter` | Search by name. `/` and `Enter` shows all again |
| `N` `P` or `→` `←` | Next and previous page |

## Install
```mermaid
graph TD
    Start[Install / Repair] --> Mode{Automatic or guided}
    Mode -- Guided --> Ask[Address, port, subnet, Web UI, firewall]
    Mode -- Automatic --> Defaults[Defaults, or the existing settings]
    Ask --> Packages[Install packages]
    Defaults --> Packages
    Packages --> VPN[Keys, wg0.conf, firewall, WireGuard up]
    VPN --> Docker[Build and start the API, and the Web UI if chosen]
    Docker --> Result[Result, and the first Web UI password]
```

WireGuard and the firewall start before Docker. If the API or the Web UI fails, the VPN still works and the installer shows a warning.

## Commands

| Command | What it does |
|---------|--------------|
| `samnet peer list [--json]` | List peers with status and usage |
| `samnet peer add NAME [--ip X] [SETTINGS]` | Create a peer |
| `samnet peer set NAME SETTINGS` | Change a peer |
| `samnet peer show NAME` | Print the client config |
| `samnet peer qr NAME` | Print the client config as QR code |
| `samnet peer enable NAME` / `disable NAME` | Allow or block a peer |
| `samnet peer rename NAME NEW` | Rename a peer |
| `samnet peer rotate NAME` | New keys. The device needs the new config |
| `samnet peer remove NAME` | Delete a peer |
| `samnet reconcile` | Repair differences between database, files and WireGuard |
| `samnet backup [FOLDER]` | Write a backup, print its path |
| `samnet backup --auto on\|off\|status [N]` | Daily backup, keeps the last N (default 7) |
| `samnet restore FILE [--yes]` | Restore a backup |
| `samnet --zero-touch`, `--install`, `-z` | Install or repair without questions |
| `samnet --interactive`, `-i` | Guided install |
| `samnet --status` | Print the status |
| `samnet --reset-password` | New random Web UI password for `admin` |
| `samnet --rebuild` | Rebuild the API and Web UI containers |
| `samnet --update` / `--check-update` | Update, or only show the versions |
| `samnet --check-expiry` | Delete expired peers, apply data limits (cron runs this) |
| `samnet --uninstall` | Remove SamNet-WG |
| `samnet --version`, `--help`, `--no-color` | Version, help, output without colors |

Settings for `peer add` and `peer set`:

| Setting | What it does |
|---------|--------------|
| `--days N` | Delete the peer after N days, 0 = never |
| `--limit GB` | Block the peer after this much data, 0 = no limit |
| `--monthly` / `--total` | The limit starts again on the 1st of each month, or never |
| `--routes LIST` | What the device sends through the VPN: `all`, `vpn`, or networks such as `vpn,192.168.1.0/24` |
| `--reset-usage` | Count from zero again (only `peer set`) |

Exit code 0 means done, 1 means failed or an unknown argument. `--status` returns 1 when the VPN is down.
