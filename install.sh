#!/bin/bash
# ══════════════════════════════════════════════════════════════════════════════
# SamNet-WG One-Line Installer
# https://github.com/SamNet-dev/wg-orchestrator
#
# Usage:
#   curl -sSL https://raw.githubusercontent.com/SamNet-dev/wg-orchestrator/main/install.sh | sudo bash
#   wget -qO- https://raw.githubusercontent.com/SamNet-dev/wg-orchestrator/main/install.sh | sudo bash
#
# Options (with a pipe: ... | sudo bash -s -- --zero-touch):
#   --zero-touch, -z    Skip interactive prompts (auto-configure)
#   --branch BRANCH     Install from a specific branch (default: main)
#   --download-only     Replace the program files and stop (used by samnet --update)
#
# Safe to run again: client configs and settings are never touched here.
# ══════════════════════════════════════════════════════════════════════════════

set -euo pipefail

REPO_URL="https://github.com/SamNet-dev/wg-orchestrator.git"
INSTALL_DIR="/opt/samnet"
BRANCH="${SAMNET_BRANCH:-main}"
ZERO_TOUCH=false
DOWNLOAD_ONLY=false
NEW_DIR=""

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
RESET='\033[0m'

ok()   { echo -e "       ${GREEN}✓${RESET} $1"; }
warn() { echo -e "       ${YELLOW}$1${RESET}"; }
die()  { echo -e "${RED}ERROR: $1${RESET}" >&2; [[ -z "${2:-}" ]] || echo -e "       $2" >&2; exit 1; }

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --zero-touch|-z) ZERO_TOUCH=true; shift ;;
            --download-only) DOWNLOAD_ONLY=true; shift ;;
            --branch)
                [[ -n "${2:-}" && "${2:-}" != -* ]] || die "--branch requires a value"
                BRANCH="$2"; shift 2
                ;;
            *) die "Unknown option: $1" "Options: --zero-touch, --branch BRANCH, --download-only" ;;
        esac
    done
}

show_banner() {
    echo ""
    echo -e "${CYAN}${BOLD}"
    echo "╔════════════════════════════════════════════════════════════════════════════╗"
    echo "║                                                                            ║"
    echo "║   ███████╗ █████╗ ███╗   ███╗███╗   ██╗███████╗████████╗     ██╗    ██╗ ██████╗  ║"
    echo "║   ██╔════╝██╔══██╗████╗ ████║████╗  ██║██╔════╝╚══██╔══╝     ██║    ██║██╔════╝  ║"
    echo "║   ███████╗███████║██╔████╔██║██╔██╗ ██║█████╗     ██║        ██║ █╗ ██║██║  ███╗ ║"
    echo "║   ╚════██║██╔══██║██║╚██╔╝██║██║╚██╗██║██╔══╝     ██║        ██║███╗██║██║   ██║ ║"
    echo "║   ███████║██║  ██║██║ ╚═╝ ██║██║ ╚████║███████╗   ██║        ╚███╔███╔╝╚██████╔╝ ║"
    echo "║   ╚══════╝╚═╝  ╚═╝╚═╝     ╚═╝╚═╝  ╚═══╝╚══════╝   ╚═╝         ╚══╝╚══╝  ╚═════╝  ║"
    echo "║                                                                            ║"
    echo "║                    One-Line Installer                                      ║"
    echo "║                                                                            ║"
    echo "╚════════════════════════════════════════════════════════════════════════════╝"
    echo -e "${RESET}"
    echo ""
}

detect_os() {
    local ID="" ID_LIKE="" PRETTY_NAME=""
    [[ -f /etc/os-release ]] || die "Cannot detect OS. /etc/os-release not found."
    # shellcheck disable=SC1091
    source /etc/os-release
    case " $ID $ID_LIKE " in
        *" debian "*|*" ubuntu "*|*" raspbian "*) command -v apt-get &>/dev/null && PKG_MGR="apt-get" ;;
        *" rhel "*|*" fedora "*|*" centos "*)     command -v dnf &>/dev/null && PKG_MGR="dnf" ;;
    esac
    [[ -n "${PKG_MGR:-}" ]] || die "${PRETTY_NAME:-This system} is not supported. Nothing was changed." \
        "Supported: Debian, Ubuntu, Raspberry Pi OS, Fedora, RHEL, Rocky, AlmaLinux and systems based on them."
    ok "Detected: ${BOLD}${PRETTY_NAME:-$ID}${RESET}"
}

install_pkg() {
    local pkg="$1" log
    command -v "$pkg" &>/dev/null && return 0
    echo "       Installing $pkg..."
    if [[ "$PKG_MGR" == "apt-get" ]]; then
        apt-get -o DPkg::Lock::Timeout=120 update -qq &>/dev/null || true
        log=$(DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=120 install -y -qq "$pkg" 2>&1) || true
    else
        log=$(dnf install -y -q "$pkg" 2>&1) || true
    fi
    command -v "$pkg" &>/dev/null || { tail -n 5 <<< "$log" >&2; die "Failed to install $pkg"; }
}

# Downloads to a temporary folder first; nothing changes until that is complete.
# Then only files that belong to the program are replaced. clients/, credentials
# and anything else in the folder are not moved, so running containers keep them too.
download() {
    local path name
    mkdir -p "$INSTALL_DIR"
    exec 9>"$INSTALL_DIR/.install.lock"
    flock -n 9 || die "Another install or update is running."
    rm -rf "$INSTALL_DIR"/.new.??????    # left over from an interrupted run

    NEW_DIR=$(mktemp -d "$INSTALL_DIR/.new.XXXXXX")
    trap 'rm -rf "${NEW_DIR:?}"' EXIT
    GIT_TERMINAL_PROMPT=0 git clone --depth 1 --branch "$BRANCH" --quiet "$REPO_URL" "$NEW_DIR/src" </dev/null 9>&- \
        || die "Download failed. Nothing was changed." "Check: Internet connection, branch name '$BRANCH'"
    if [[ ! -d "$NEW_DIR/src/services" ]] || ! bash -n "$NEW_DIR/src/samnet.sh"; then
        die "The download is incomplete. Nothing was changed."
    fi
    chmod 755 "$NEW_DIR/src/samnet.sh"

    mkdir "$NEW_DIR/old"
    for path in "$NEW_DIR/src"/* "$NEW_DIR/src"/.[!.]*; do
        name="${path##*/}"
        [[ -e "$path" && "$name" != "clients" && "$name" != "samnet.sh" ]] || continue
        if [[ -e "$INSTALL_DIR/$name" || -L "$INSTALL_DIR/$name" ]]; then mv "$INSTALL_DIR/$name" "$NEW_DIR/old/"; fi
        mv "$path" "$INSTALL_DIR/$name"
    done
    mv -f "$NEW_DIR/src/samnet.sh" "$INSTALL_DIR/samnet.sh"
    ok "Downloaded to ${BOLD}$INSTALL_DIR${RESET}"
}

link_command() {
    # v1.0.4 kept a second copy here that updates never reached
    ln -sfn samnet.sh "$INSTALL_DIR/samnet"
    if [[ -d /usr/local/bin/samnet && ! -L /usr/local/bin/samnet ]]; then
        rmdir /usr/local/bin/samnet || die "/usr/local/bin/samnet is a folder with files in it. Move it away and try again."
    fi
    ln -sfn "$INSTALL_DIR/samnet.sh" /usr/local/bin/samnet
    ok "Command ${BOLD}samnet${RESET} is now available"
}

# In a function, so a download of this script that breaks off halfway runs nothing.
main() {
    parse_args "$@"
    [[ $EUID -eq 0 ]] || die "This installer must be run as root." "Try: curl -sSL ... | ${BOLD}sudo${RESET} bash"
    if [[ "$ZERO_TOUCH" == "false" && "$DOWNLOAD_ONLY" == "false" ]] && ! { : </dev/tty; } 2>/dev/null; then
        die "No terminal for the guided setup. Nothing was changed." "For an unattended install add: --zero-touch"
    fi

    [[ "$DOWNLOAD_ONLY" == "true" ]] || show_banner
    echo -e "${CYAN}[1/4]${RESET} Detecting system..."
    detect_os
    echo -e "${CYAN}[2/4]${RESET} Checking dependencies..."
    install_pkg git
    install_pkg curl
    ok "Dependencies ready"
    echo -e "${CYAN}[3/4]${RESET} Downloading SamNet-WG..."
    download
    echo -e "${CYAN}[4/4]${RESET} Setting up..."
    link_command

    # exec below does not run the EXIT trap
    rm -rf "${NEW_DIR:?}"; trap - EXIT
    exec 9>&-
    [[ "$DOWNLOAD_ONLY" == "false" ]] || exit 0

    echo ""
    echo -e "${GREEN}${BOLD}Download complete!${RESET}"
    echo ""
    if [[ "$ZERO_TOUCH" == "true" ]]; then
        echo -e "${CYAN}Starting zero-touch installation...${RESET}"
        echo ""
        exec "$INSTALL_DIR/samnet.sh" --zero-touch </dev/null
    fi
    # stdin is the script itself when piped, so read keys from the terminal
    if [[ -f /etc/wireguard/wg0.conf ]]; then
        echo -e "${BOLD}Press Enter to open the menu...${RESET}"
        read -r </dev/tty || true
        exec "$INSTALL_DIR/samnet.sh" </dev/tty
    fi
    echo -e "${BOLD}Press Enter to start the guided setup...${RESET}"
    read -r </dev/tty || true
    exec "$INSTALL_DIR/samnet.sh" --interactive </dev/tty
}

main "$@"
