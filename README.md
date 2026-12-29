<div align="center">
<pre>
╔═══════════════════════════════════════════════════════════════════════════════════════╗
║                                                                                       ║
║  ███████╗ █████╗ ███╗   ███╗███╗   ██╗███████╗████████╗      ██╗    ██╗ ██████╗       ║
║  ██╔════╝██╔══██╗████╗ ████║████╗  ██║██╔════╝╚══██╔══╝      ██║    ██║██╔════╝       ║
║  ███████╗███████║██╔████╔██║██╔██╗ ██║█████╗     ██║   █████╗██║ █╗ ██║██║  ███╗      ║
║  ╚════██║██╔══██║██║╚██╔╝██║██║╚██╗██║██╔══╝     ██║   ╚════╝██║███╗██║██║   ██║      ║
║  ███████║██║  ██║██║ ╚═╝ ██║██║ ╚████║███████╗   ██║         ╚███╔███╔╝╚██████╔╝      ║
║  ╚══════╝╚═╝  ╚═╝╚═╝     ╚═╝╚═╝  ╚═══╝╚══════╝   ╚═╝          ╚══╝╚══╝  ╚═════╝       ║
║                                                                                       ║
║                      Z E R O - T O U C H   W I R E G U A R D                          ║
║                        V P N   O R C H E S T R A T O R                                ║
║                                                                                       ║
║                             [ v1.1.0 - samnet-wg ]                                    ║
║                                                                                       ║
╚═══════════════════════════════════════════════════════════════════════════════════════╝
</pre>
</div>

<div align="center">

[![Version](https://img.shields.io/badge/version-1.1.0-blue.svg)](https://github.com/SamNet-dev/wg-orchestrator)
[![License](https://img.shields.io/badge/license-MIT-green.svg)](LICENSE)
[![Platform](https://img.shields.io/badge/platform-Linux-orange.svg)]()
[![WireGuard](https://img.shields.io/badge/WireGuard-Enabled-purple.svg)]()

*One script. Full deployment. Complete control.*


<p align="center">
  <a href="https://packetspan.com">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/SamNet-dev/SamNet-dev/main/assets/packetspan-dark.png">
      <img src="https://raw.githubusercontent.com/SamNet-dev/SamNet-dev/main/assets/packetspan-light.png" width="640" alt="PacketSpan: learn networking with free CCNA labs in your browser">
    </picture>
  </a>
  <br>
  <sub>From the maker of wg-orchestrator: <a href="https://packetspan.com">packetspan.com</a> &nbsp;·&nbsp; <a href="https://packetspan.com/fa">نسخه فارسی</a></sub>
</p>

</div>

---

## ❓ What is it?

**SamNet-WG** turns a Linux server into a WireGuard VPN server and manages its clients (peers).

You can manage it in three ways, and all of them work on the same data:
1.  **Terminal menu**: `sudo samnet`
2.  **Command line**: `sudo samnet peer add phone`, for scripts
3.  **Web page** (optional): a React dashboard for your browser

A peer that you add in one place shows up in the others. The menu and the command line keep working when the API is down.

---

## 📸 Screenshots

<div align="center">

### 🖥️ Terminal menu
*The main menu, and the page of one peer*

![SamNet-WG terminal menu](tui.png)

---

### 🌐 Web User Interface
*Modern React-based dashboard for remote administration*

![SamNet-WG Web UI](webui.png)

</div>

---

## ✨ Features

### 👥 Peers
- **QR codes** in the terminal and in the browser.
- **Temporary peers**: deleted automatically after the number of days you set. You can change or remove the date later.
- **Data limits**, in total or per month: a peer is blocked when it reaches the limit. A monthly limit starts again on the 1st.
- **Split tunnel**: choose per peer what goes through the VPN: everything, only the VPN network, or the networks you name.
- **Disable, rename, rotate keys**, and add or remove many peers at once.
- **Usage** per peer, with the history of deleted peers for 90 days.

### 🔥 Firewall
You choose who controls the firewall:
- **samnet**: SamNet-WG blocks incoming traffic except SSH, the VPN, the Web UI and the ports you open in the menu.
- **external**: your own firewall (UFW, firewalld) stays in charge. SamNet-WG only opens the VPN port there.
- **none**: SamNet-WG does not filter ports.

It uses its own nftables tables, so the rules of Docker and other programs stay as they are.

### 🤝 Next to other software
| On the same server | What SamNet-WG does |
|:---|:---|
| **UFW, firewalld** | Uses mode *external* by itself. Opens the VPN port there, and in firewalld trusts `wg0` |
| **Docker** and its containers | Leaves their rules and published ports alone |
| **Nginx, Apache** or anything on port 80 | The Web UI takes 8080, 8081, 8088 or 8880 instead |
| **Another WireGuard tunnel** | Uses only `wg0`. Picks a free UDP port and a subnet that does not overlap |
| **fail2ban** | Keeps running, its rules stay |
| **SSH on another port** | Finds the real port and keeps it open |

### 🧰 Operations
- **Backup and restore** in one file, also on a new server. A backup is checked before anything is changed.
- **Daily backup**, off by default: every night, keeps the last 7 or as many as you want.
- **Repair**: running the installer again repairs the setup and keeps your settings and peers.
- **Keeps what it finds**: an existing hand-made `wg0.conf` is adopted, peers included.
- **Dynamic DNS**: DuckDNS, Cloudflare or your own webhook.
- **HTTPS** for the Web UI with a Let's Encrypt certificate.
- **Uninstall** removes only what SamNet-WG created, and offers a backup first.

---

## 🧭 How it works

### The parts

```mermaid
flowchart TB
    you([You])
    subgraph server [Your server]
        cli["samnet<br/>menu and command line"]
        ui["Web UI<br/>nginx, port 80 or 443<br/><i>optional</i>"]
        api["API<br/>Go, 127.0.0.1:8766"]
        lock{{"one shared lock"}}
        db[("Database<br/>samnet.db")]
        conf["wg0.conf<br/>client files"]
        wg["wg0<br/>WireGuard in the kernel"]
    end
    you -->|SSH| cli
    you -->|browser| ui
    ui --> api
    cli --> lock
    api --> lock
    lock --> db
    lock --> conf
    lock --> wg
```

- The **database** is the reference. `wg0.conf`, the client files and the running interface follow it.
- The terminal and the API change the same things. The **lock** makes one wait for the other, so nothing is overwritten.
- The API runs in a container and also counts traffic, applies data limits, deletes expired peers and updates dynamic DNS. A cron job does the limits and expiry too, so they work when the API is off.

### Where the traffic goes

```mermaid
flowchart LR
    phone["Phone<br/>10.100.0.2"] ==>|"encrypted, UDP 51820"| wan["Server<br/>public address"]
    wan --> wg0["wg0<br/>10.100.0.1"]
    wg0 -->|"NAT: leaves with the<br/>server's address"| internet((Internet))
    wg0 -->|VPN network| laptop["Laptop<br/>10.100.0.3"]
```

With a **split tunnel**, the phone sends only the networks you choose into the VPN. The rest uses its normal connection.

### What happens when you add a peer

```mermaid
sequenceDiagram
    actor You
    participant S as samnet or API
    participant D as Database
    participant F as Files
    participant W as wg0
    You->>S: add "phone"
    S->>S: take the lock, make keys
    S->>D: find a free address, save the peer
    S->>F: write phone.conf and wg0.conf
    S->>W: add the peer, others stay connected
    alt a step fails
        S->>S: undo the earlier steps, say why
    end
    S-->>You: QR code
```

### The life of a peer

```mermaid
stateDiagram-v2
    direction LR
    [*] --> Active: add
    Active --> Disabled: disable
    Disabled --> Active: enable
    Active --> Blocked: data limit reached
    Blocked --> Active: new month, higher limit<br/>or usage reset
    Active --> [*]: remove or expired
    Disabled --> [*]: remove or expired
    Blocked --> [*]: remove or expired
```

More detail: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)

---

## 🚀 Quick Start

### One-Line Install (Recommended)

```bash
curl -sSL https://raw.githubusercontent.com/SamNet-dev/wg-orchestrator/main/install.sh | sudo bash
```

This downloads SamNet-WG to `/opt/samnet` and opens the menu. Choose `2` (Install / Repair), then the automatic or the step-by-step install.

### Manual Install

```bash
git clone https://github.com/SamNet-dev/wg-orchestrator.git
cd wg-orchestrator
sudo ./samnet.sh
```

### Zero-Touch Install (Scripted/Automated)

```bash
curl -sSL https://raw.githubusercontent.com/SamNet-dev/wg-orchestrator/main/install.sh | sudo bash -s -- --zero-touch
```

This asks nothing and installs without the Web UI. You can turn the Web UI on later: `sudo samnet` → Advanced Tools → Web UI Settings.

### Web UI login

The user is `admin`. The installer creates a random password, shows it once at the end and saves it in `/root/.samnet-wg_initial_credentials`. Delete that file after your first login. For a new password: `sudo samnet --reset-password`.

If you come from an older version and still use the password `changeme`, the Web UI asks you to change it at the next login.

---

## 💻 Usage

### Terminal Interface

```bash
sudo samnet    # Launch main menu
```

Mark a line with `↑` `↓` and press `Enter`, or press the key in brackets. `B` or `Esc` goes back. In lists you can also type a number, search with `/`, and mark several peers with the space bar in Bulk Remove. `3`, then `4` opens the peer list; every peer has a page with all its actions.

| Key | Menu Option | Description |
|:---:|-------------|-------------|
| `1` | 📊 Status Dashboard | WireGuard, API, who is online, which peers need attention |
| `2` | 🔧 Install / Repair | Automatic or guided install, repair |
| `3` | 👥 Peer Management | Create, limit, disable, QR codes, backup |
| `4` | 🔐 Security & Access | Firewall ports and rules, audit log |
| `5` | 📈 Observability | Live traffic, health check, logs |
| `6` | ⚙️ Advanced Tools | Diagnostics, DDNS, Web UI settings |
| `7` | 📖 Docs / About | Version and file locations |
| `8` | 🗑️ Uninstall | Remove SamNet-WG, with a backup first |
| `9` | 📱 Client Guide | Set up phones and computers |
| `Q` | 🚪 Quit | Exit the application |

### Command Line

```bash
sudo samnet peer add phone                       # new peer
sudo samnet peer add guest --days 7 --limit 10   # deleted after 7 days, blocked after 10 GB
sudo samnet peer add kid --limit 50 --monthly    # 50 GB per month
sudo samnet peer set laptop --routes vpn         # split tunnel: only the VPN network
sudo samnet peer set guest --days 30             # change the expiry; 0 = never
sudo samnet peer set kid --reset-usage           # count from zero again; --total = no monthly restart
sudo samnet peer qr phone                        # QR code for the WireGuard app
sudo samnet peer show phone > phone.conf         # config file for a computer
sudo samnet peer list                            # add --json for scripts
sudo samnet peer disable phone                   # and: enable, rename, rotate, remove

sudo samnet --status                             # exit code 1 if the VPN is down
sudo samnet backup                               # writes to /root/samnet-backups
sudo samnet backup --auto on 14                  # every night, keep the last 14
sudo samnet restore FILE
sudo samnet --update                             # update to the latest version
sudo samnet --uninstall
```

`samnet --help` lists everything. A command that fails returns exit code 1.

---

## 📁 File Locations

| Path | Description |
|------|-------------|
| `/opt/samnet/` | The program. `/usr/local/bin/samnet` links to `samnet.sh` here. |
| `/opt/samnet/clients/` | Client configs (`.conf`). They contain private keys. |
| `/var/lib/samnet-wg/` | Database (`samnet.db`) and the key that encrypts stored private keys (`master.key`). |
| `/etc/wireguard/` | WireGuard config (`wg0.conf`) and server keys. |
| `/etc/samnet/`, `/etc/samnet-ports.nft` | Firewall script and rules. |
| `/etc/cron.d/samnet-wg` | Checks expired peers and data limits every 5 minutes. |
| `/root/samnet-backups/` | Backups. |
| `/root/.samnet-wg_initial_credentials` | First Web UI password (delete after use). |

Logs are in the system journal and in Docker: `journalctl -u wg-quick@wg0` and `docker logs samnet-wg-api`.

---

## 🔒 Security

- The API listens on `127.0.0.1` only. The Web UI is the only part that other computers can reach.
- In LAN mode the Web UI uses plain HTTP. Use it only in a network you trust, or through the VPN. Turn on HTTPS before you open it to the internet.
- Passwords are stored as **Argon2id** hashes. Login attempts are limited, and an account is locked for a while after repeated wrong passwords.
- Requests that change something need a **CSRF token**.
- Private keys in the database are encrypted with `master.key`. The client files in `/opt/samnet/clients/` are not encrypted; only root can read them.
- The API container runs as root with the `NET_ADMIN` capability on the host network, because it changes `wg0`.
- A backup file contains all keys. Keep it as safe as a password.

---

## 📋 Requirements

- **OS**: Debian, Ubuntu, Raspberry Pi OS and other Debian-based systems, or Rocky Linux, AlmaLinux, CentOS and Fedora. The installer stops on other systems. Tested on Ubuntu 24.04, Debian 12 and Rocky Linux 9.
- **systemd**, and a kernel with WireGuard (5.6 or newer has it built in)
- **Docker** for the API and the Web UI. The installer installs it.
- **Network**: a public IP or port forwarding for the VPN port (UDP 51820 by default)

---

## 🆕 What is new

### v1.1.0

- **New:** monthly data limits, split tunnel, changeable expiry dates, daily backups, a full command line, usage reset, Cloudflare DDNS and a Web UI port setting.
- **Better terminal menu:** arrow keys, search, a page per peer with all actions, a dashboard that shows peers near their limit or end date. It fits small windows and no longer flickers.
- **Safer peers:** the terminal and the API now share one lock and undo half-finished changes. Older versions could drop other peers from `wg0.conf` when one was deleted. The update puts them back.
- **Safer server:** no default password, the API listens on `127.0.0.1` only, SSH stays open on any port, and firewall rules of other programs stay as they are.
- **Backups** are checked before a restore changes anything.
- **Rocky Linux, AlmaLinux and Fedora** can be installed.

Update from an older version: `sudo samnet --update`, or run the install command again. Your peers, keys and settings stay, and devices keep their configs.

---

## 🤝 Contributing


Contributions welcome!

```bash
git clone https://github.com/SamNet-dev/wg-orchestrator.git
cd wg-orchestrator

# Tests for samnet.sh. They run in containers and change nothing on your computer.
tests/run.sh
```

All tests: [docs/RELEASE_PLAYBOOK.md](docs/RELEASE_PLAYBOOK.md)

---

## 📄 License

MIT License - See [LICENSE](LICENSE) for details.

---

<div align="center">

Built with ❤️ by [Sam]

</div>
## 💖 Support

If this project helps you, consider supporting continued development:

**[samnet.dev/donate](https://www.samnet.dev/donate/)**

