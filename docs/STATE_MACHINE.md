# Install, Repair and Rollback

`install.sh` only downloads the program to `/opt/samnet` and starts `samnet.sh`. The installation itself is done by `samnet.sh`.

## install.sh
1.  Check root rights and the Linux distribution. It stops on an unsupported one.
2.  Install `git` and `curl` if they are missing.
3.  Download into a temporary folder and check it. The old program is replaced only after that.
4.  Start the menu, or the automatic install with `--zero-touch`.

## samnet.sh --install
1.  **Read what is there.** Existing settings stay; only empty ones get a default. A hand-made `wg0.conf` is saved as `wg0.conf.before-samnet` and adopted with its peers.
2.  **Install packages.**
3.  **Start the VPN**: server keys, `wg0.conf`, firewall, WireGuard.
4.  **Start the API**, and the Web UI if it is turned on.
5.  **Create the admin login**, only if there is no user yet.

Running it again is safe and repairs what is missing.

## If something fails
- **VPN fails**: the exit code is not 0.
- **API or Web UI fails**: the VPN keeps running, and a warning shows what failed. Fix the cause and run `sudo samnet --rebuild`.

## Restore
1.  Check the archive: complete, no unexpected files, database readable, keys valid. Nothing has changed until here.
2.  Save the current state as `/root/samnet-backups/before-restore-*`. If that fails, stop.
3.  Stop the API and WireGuard, replace the files, start both.
4.  If step 3 fails, put the saved state back.

## Files
- `wg0.conf`, client configs and firewall rules are written to a temporary file and then renamed, so a crash does not leave half a file.
- All programs that change peers use the lock `/etc/wireguard/.samnet.lock`.
