# Checklist for a Live Server

Nothing here is ticked for you. Go through it on your own server.

## Before the install
- [ ] The system is Debian-based (Debian, Ubuntu, Raspberry Pi OS) or from the RHEL family (Rocky, Alma, CentOS, Fedora), with systemd.
- [ ] The server has a public IPv4 address, or your router forwards the VPN port (UDP 51820 by default) to it.
- [ ] If your provider has its own firewall, the VPN port is open there too.
- [ ] You have a second way into the server (console of the provider) in case the firewall locks you out.

## After the install
- [ ] `sudo samnet --status` shows WireGuard as up (`echo $?` prints 0).
- [ ] A phone or computer outside your network connects and opens a website.
- [ ] A new SSH connection still works.
- [ ] After a reboot, `sudo samnet --status` shows WireGuard as up again.

## Security
- [ ] You saved the Web UI password and deleted `/root/.samnet-wg_initial_credentials`.
- [ ] The Web UI uses HTTPS, or only a trusted network can reach it.
- [ ] `sudo ss -ltnp | grep 8766` shows the API on `127.0.0.1` only.
- [ ] Security & Access → Firewall Ports shows only the ports you want.

## Backup
- [ ] `sudo samnet backup` works, and you copied the file to another computer.
- [ ] You keep that copy safe: it contains all private keys.
