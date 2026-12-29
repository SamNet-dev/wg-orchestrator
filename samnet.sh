#!/bin/bash
# ══════════════════════════════════════════════════════════════════════════════
# SamNet-WG Unified Manager, Installer & CLI/TUI
# License: MIT
#
# This is the SINGLE unified script that handles:
#   - Zero-touch installation
#   - Step-by-step wizard
#   - Full TUI management interface
#   - All CLI operations
#   - System repair and maintenance
# ══════════════════════════════════════════════════════════════════════════════

# Enabled UTF-8 for TUI
export LC_ALL=C.UTF-8

# ══════════════════════════════════════════════════════════════════════════════
# 1. GLOBAL CONFIGURATION
# ══════════════════════════════════════════════════════════════════════════════

readonly SAMNET_VERSION="1.1.0"
readonly APP_NAME="SamNet-WG"

# ══════════════════════════════════════════════════════════════════════════════
# 1.5 INTEGRITY & SELF-HEALING
# ══════════════════════════════════════════════════════════════════════════════
# Only when executing from a file (not piped via curl)
if [[ -f "$0" ]]; then
    if ! syntax_error=$(bash -n "$0" 2>&1); then
        echo "ERROR: $0 is damaged (syntax error). Nothing was changed."
        echo "$syntax_error"
        echo "Reinstall it with the command from https://github.com/SamNet-dev/wg-orchestrator"
        exit 1
    fi
fi

readonly AUTHOR="SamNet Technologies"
readonly WEBSITE="samnet.dev"
readonly TAGLINE="WireGuard Orchestrator & Management Platform"

# Paths (samnet-wg specific to avoid conflicts with other samnet products)
readonly DB_PATH="/var/lib/samnet-wg/samnet.db"
readonly WG_CONF="/etc/wireguard/wg0.conf"
readonly INSTALL_DIR="/opt/samnet"
readonly CRED_FILE="/root/.samnet-wg_initial_credentials"

readonly REPO_RAW_URL="https://raw.githubusercontent.com/SamNet-dev/wg-orchestrator"

# State
NOCOLOR=false
INTERACTIVE=false
TERM_COLS=80
TERM_ROWS=24

# Folder of the real script file, also when started through /usr/local/bin/samnet
DIR=$(dirname "$(realpath "${BASH_SOURCE[0]:-$0}" 2>/dev/null || echo "$PWD/samnet.sh")")

# ══════════════════════════════════════════════════════════════════════════════
# 2. SAMNET TERMINAL UI FRAMEWORK
# ══════════════════════════════════════════════════════════════════════════════
#
# A custom-built terminal UI system designed to make SamNet feel like
# professional infrastructure software, not a bash script.
#
# Design Philosophy:
# - Every screen is a composed layout, not printed text
# - Visual consistency across all interactions
# - Operator trust through polish and predictability
# - Retro-futuristic aesthetic with modern functionality
#
# ══════════════════════════════════════════════════════════════════════════════

# ─── Theme & Color Engine ─────────────────────────────────────────────────────

init_colors() {
    if [[ "$NOCOLOR" == true ]] || ! [[ -t 1 ]]; then
        # No-color mode: all color codes empty
        T_RESET="" T_BOLD="" T_DIM="" T_ITALIC="" T_UNDERLINE="" T_BLINK="" T_REVERSE=""
        T_BLACK="" T_RED="" T_GREEN="" T_YELLOW="" T_BLUE="" T_MAGENTA="" T_CYAN="" T_WHITE=""
        T_ORANGE="" T_GRAY="" T_MUTED="" T_BG_SELECT="" T_BG="" T_FG=""
        # Legacy compatibility
        C_RESET="" C_BOLD="" C_DIM="" C_RED="" C_GREEN="" C_YELLOW="" C_BLUE="" C_CYAN="" C_MAGENTA="" C_WHITE="" C_ORANGE=""
    else
        # SamNet Theme: Amber/Orange primary, Cyan accent, Dark background assumed
        T_RESET=$'\033[0m'
        T_BOLD=$'\033[1m'
        T_DIM=$'\033[2m'
        T_ITALIC=$'\033[3m'
        T_UNDERLINE=$'\033[4m'
        T_BLINK=$'\033[5m'
        T_REVERSE=$'\033[7m'
        
        # Core palette (256-color safe)
        T_BLACK=$'\033[38;5;232m'
        T_RED=$'\033[38;5;196m'
        T_GREEN=$'\033[38;5;82m'
        T_YELLOW=$'\033[38;5;220m'
        T_BLUE=$'\033[38;5;39m'
        T_MAGENTA=$'\033[38;5;201m'
        T_CYAN=$'\033[38;5;51m'
        T_WHITE=$'\033[38;5;255m'
        T_ORANGE=$'\033[38;5;208m'
        T_GRAY=$'\033[38;5;240m'
        T_MUTED=$'\033[38;5;248m'
        
        # Background accents
        T_BG_HIGHLIGHT=$'\033[48;5;236m'
        T_BG_SELECT=$'\033[48;5;238m'
        T_BG_DANGER=$'\033[48;5;52m'
        
        # Legacy compatibility
        C_RESET="$T_RESET" C_BOLD="$T_BOLD" C_DIM="$T_DIM"
        C_RED="$T_RED" C_GREEN="$T_GREEN" C_YELLOW="$T_YELLOW"
        C_BLUE="$T_BLUE" C_CYAN="$T_CYAN" C_MAGENTA="$T_MAGENTA"
        C_WHITE="$T_WHITE" C_ORANGE="$T_ORANGE"
    fi

}


# ─── Terminal Control ─────────────────────────────────────────────────────────


get_term_size() {
    # Also right inside $( ), where standard output is not the terminal.
    read -r TERM_ROWS TERM_COLS 2>/dev/null < <(stty size 2>/dev/null </dev/tty || echo "24 80")
    [[ "$TERM_COLS" =~ ^[1-9][0-9]*$ && "$TERM_ROWS" =~ ^[1-9][0-9]*$ ]] || { TERM_COLS=80; TERM_ROWS=24; }
    # Minimum dimensions
    [[ $TERM_COLS -lt 60 ]] && TERM_COLS=60
    [[ $TERM_ROWS -lt 14 ]] && TERM_ROWS=14
    return 0
}

ui_clear() { [[ -n "${UI_FRAME:-}" ]] || printf '\033[2J\033[H'; }
ui_hide_cursor() { printf '\033[?25l'; }
ui_show_cursor() { printf '\033[?25h'; }
# Alternate screen buffer - creates a separate "app space"
ui_enter_app() {
    UI_APP=true
    tput smcup 2>/dev/null || true  # Enter alternate screen
    ui_hide_cursor
    stty -echo 2>/dev/null || true
}

ui_exit_app() {
    if [[ "$UI_APP" == "true" ]]; then
        ui_show_cursor
        tput rmcup 2>/dev/null || true  # Exit alternate screen
    fi
    UI_APP=false
    # Only touch the terminal when something changed it: stty stops a background job.
    if [[ -n "$UI_STTY" && "$(stty -g 2>/dev/null)" != "$UI_STTY" ]]; then stty "$UI_STTY" 2>/dev/null; fi
    printf "${T_RESET:-}"
}

UI_APP=false
UI_STTY=""         # terminal settings from before we changed them
EXIT_CLEANUP=()    # files to delete when the program ends, for whatever reason

# The only EXIT trap. Ctrl-C, SIGTERM and SIGHUP end bash and run it too;
# trapping those signals would delay them until the next key press.
on_exit() {
    [[ "$BASHPID" == "$$" ]] || return
    # A $(read_key) subshell outlives a killed parent and would eat the next
    # key typed in the shell. Only our own subshells: apt or docker may finish.
    local kid kids=""
    read -r kids 2>/dev/null < "/proc/$$/task/$$/children"
    for kid in $kids; do
        [[ "/proc/$kid/exe" -ef "/proc/$$/exe" ]] && kill "$kid" 2>/dev/null
    done
    ui_exit_app
    if [[ ${#EXIT_CLEANUP[@]} -gt 0 ]]; then rm -f "${EXIT_CLEANUP[@]}"; fi
}

# ─── Layout System ────────────────────────────────────────────────────────────

# Repeat a character N times (UTF-8 safe)
ui_repeat() {
    local char="$1" count="$2"
    local result="" i
    for ((i=0; i<count; i++)); do result+="$char"; done
    printf "%s" "$result"
}

# Horizontal rule with optional label
ui_rule() {
    local label="${1:-}"
    local char="${2:-─}"
    local width=$((TERM_COLS - 4))
    
    if [[ -n "$label" ]]; then
        local label_len=${#label}
        local left_len=$(( (width - label_len - 2) / 2 ))
        local right_len=$(( width - label_len - 2 - left_len ))
        printf "  ${T_GRAY}%s ${T_CYAN}${T_BOLD}%s${T_RESET}${T_GRAY} %s${T_RESET}\n" \
            "$(ui_repeat "$char" $left_len)" "$label" "$(ui_repeat "$char" $right_len)"
    else
        printf "  ${T_GRAY}%s${T_RESET}\n" "$(ui_repeat "$char" $width)"
    fi
}

# ─── Header Component ─────────────────────────────────────────────────────────


# Minimal header for sub-screens
ui_draw_header_mini() {
    local title="$1"
    ui_clear
    printf "    ${T_GREEN}${T_BOLD}▸ SAMNET-WG${T_RESET} ${T_GRAY}│${T_RESET} ${T_WHITE}${T_BOLD}%s${T_RESET}\n" "$title"
    ui_rule
    printf "\n"
}

# ─── Footer Component ─────────────────────────────────────────────────────────

ui_draw_footer() {
    local hints="${1:-}"
    local extra="${2:-}"
    
    printf "\n"
    ui_rule
    printf "    ${T_DIM}%s${T_RESET}" "$hints"
    [[ -n "$extra" ]] && printf "  ${T_GRAY}│${T_RESET}  ${T_DIM}%s${T_RESET}" "$extra"
    printf "\n"
}

# ─── Box Components ───────────────────────────────────────────────────────────

# ui_box_draw COLOR TITLE LINE...  The right border is set by column, so it also
# fits when a line is too long or contains wide characters.
ui_box_draw() {
    local color="$1" title="$2" width=$((TERM_COLS - 8)) line; shift 2
    [[ $width -gt 92 ]] && width=92
    printf "    ${color}┌─ ${T_BOLD}%s${T_RESET}${color} %s┐${T_RESET}\n" "$title" "$(ui_repeat '─' $((width - ${#title} - 5)))"
    for line in "$@"; do
        printf "    ${color}│${T_RESET}  ${T_WHITE}%s${T_RESET}\033[%dG ${color}│${T_RESET}\n" "${line:0:$((width - 5))}" $((width + 3)) 
    done
    printf "    ${color}└%s┘${T_RESET}\n" "$(ui_repeat '─' $((width - 2)))"
}
ui_box() { ui_box_draw "$T_CYAN" "$@"; }
ui_box_info() { ui_box_draw "$T_BLUE" "$@"; }

# ui_bar PERCENT [WIDTH]: a usage bar, green, yellow from 80 and red from 100 percent.
ui_bar() {
    local pct="${1:-0}" width="${2:-20}" full color="$T_GREEN"
    (( pct > 100 )) && pct=100
    (( pct >= 80 )) && color="$T_YELLOW"; (( pct >= 100 )) && color="$T_RED"
    full=$(( (pct * width + 50) / 100 )); (( pct > 0 && full == 0 )) && full=1
    printf "%s%s%s%s%s" "$color" "$(ui_repeat '█' $full)" "$T_GRAY" "$(ui_repeat '░' $((width - full)))" "$T_RESET"
}

# ─── Menu System ──────────────────────────────────────────────────────────────

# One menu line. Inside ui_menu it also carries its key, between \x01 and \x02.
ui_menu_item() {
    local key="$1" label="$2" desc="${3:-}"
    [[ -z "${UI_FRAME:-}" ]] || printf '\001%s\002' "$key"
    printf "    ${T_CYAN}${T_BOLD}[%s]${T_RESET} ${T_WHITE}%-24s${T_RESET} ${T_MUTED}%s${T_RESET}\n" "$key" "$label" "${desc:0:$((TERM_COLS - 34))}"
}

# The same line, marked: arrow in front and a background behind it.
ui_marked() {
    local text="${1/#    /  ❯ }"
    [[ -z "$T_RESET" ]] || text="${text//"$T_RESET"/"$T_RESET$T_BG_SELECT"}"
    printf '  %s%*s%s\r%s%s%s' "$T_BG_SELECT" "$(( (TERM_COLS > 96 ? 96 : TERM_COLS) - 4 ))" "" "$T_RESET" "$T_BG_SELECT" "$text" "$T_RESET"
}

# ui_menu FUNCTION [SECONDS]: shows the screen that FUNCTION prints and waits for a
# key. The up and down arrows mark one of its menu_option lines, Enter chooses it.
# Sets KEY. After SECONDS without a key it returns 1, time to draw again; without
# SECONDS it does so only while the Web UI can change things behind our back, and
# with "-" never.
# FUNCTION runs in a subshell: what it sets is lost.
declare -A UI_MARK=()
ui_menu() {
    local fn="$1" wait="${2:-}" lines=() keys=() rows=() i line out mark rc top=0 bottom frame hint
    [[ "$wait" != "-" ]] || wait=""
    [[ -n "${2:-}" || "$(db_get_config web_ui_enabled 2>/dev/null)" != "true" ]] || wait=7
    get_term_size
    frame=$(UI_FRAME=1; "$fn")
    while IFS= read -r line; do
        if [[ "$line" == *$'\001'* ]]; then
            keys+=("${line#*$'\001'}"); keys[-1]="${keys[-1]%%$'\002'*}"
            rows+=(${#lines[@]}); line="${line%%$'\001'*}${line#*$'\002'}"
        fi
        lines+=("$line")
    done <<< "$frame"
    # Too long for the window: first the empty lines go, then the screen scrolls.
    for (( i = ${#lines[@]} - 1; i > 0 && ${#lines[@]} >= TERM_ROWS; i-- )); do
        [[ -z "${lines[i]}" ]] || continue
        lines=("${lines[@]:0:i}" "${lines[@]:i+1}")
        for mark in "${!rows[@]}"; do (( rows[mark] > i )) && rows[mark]=$((rows[mark] - 1)); done
    done
    mark="${UI_MARK[$fn]:--1}"; (( mark < ${#keys[@]} )) || mark=-1

    while true; do
        bottom=$((top + TERM_ROWS - 1))
        if (( mark >= 0 )); then
            (( rows[mark] < bottom )) || top=$((rows[mark] - TERM_ROWS + 2))
            (( rows[mark] >= top )) || top=${rows[mark]}
            (( mark > 0 )) || (( rows[mark] >= TERM_ROWS - 1 )) || top=0
        fi
        # Lines never wrap: a wrapped one would move everything below it.
        out=$'\033[?25l\033[?7l\033[H'
        for (( i = top; i < ${#lines[@]} && i < top + TERM_ROWS - 1; i++ )); do
            if (( mark >= 0 && rows[mark] == i )); then line=$(ui_marked "${lines[i]}"); else line="${lines[i]}"; fi
            out+=$'\033[2K'"$line"$'\n'
        done
        printf '%s' "$out"$'\033[J\033[?7h'

        ui_get_key "$wait"; rc=$?
        if (( rc == 1 )); then KEY=""; return 1; fi
        if (( rc == 2 )); then KEY=""; ui_input_closed; return 0; fi
        case "$KEY" in
            UP|DOWN)
                (( ${#keys[@]} > 0 )) || continue
                if [[ "$KEY" == DOWN ]]; then mark=$(( (mark + 1) % ${#keys[@]} ))
                else mark=$(( mark <= 0 ? ${#keys[@]} - 1 : mark - 1 )); fi
                UI_MARK[$fn]=$mark ;;
            LEFT|RIGHT|OTHER) ;;
            "") if (( mark >= 0 )); then KEY="${keys[mark]}"; return 0; fi ;;
            *) unset "UI_MARK[$fn]"; return 0 ;;
        esac
    done
}

# Last lines of a menu screen
ui_menu_footer() { ui_draw_footer "↑ ↓ Enter  or the key in brackets"; }

# ─── Data Display ─────────────────────────────────────────────────────────────

# Key-value pair
ui_kv() {
    local key="$1"
    local value="$2"
    local indent="${3:-4}"
    printf "%*s${T_CYAN}%-14s${T_RESET} ${T_WHITE}%s${T_RESET}\n" "$indent" "" "$key:" "$value"
}

# ─── Progress & Loading ───────────────────────────────────────────────────────

# ─── Input Components ─────────────────────────────────────────────────────────

# Input ended (terminal closed, pipe empty). Screens loop until they get a key,
# so the program has to stop. These readers run in $( ), hence the signal.
ui_input_closed() {
    [[ "${BASH_SOURCE[0]:-$0}" == "$0" ]] && kill -HUP $$
}

# Reads one key into KEY. Arrow and function keys arrive as several bytes starting
# with ESC; they become one word, so they never act as "Back" plus a letter.
# Returns 0 for a key (Enter = empty KEY), 1 for a timeout, 2 at the end of input.
ui_get_key() {
    local rc more
    KEY=""
    IFS= read -rsn1 ${1:+-t "$1"} KEY 2>/dev/null; rc=$?
    if (( rc > 128 )); then return 1; elif (( rc != 0 )); then return 2; fi
    [[ "$KEY" == $'\x1b' ]] || return 0
    IFS= read -rsn1 -t 0.1 more 2>/dev/null && [[ -n "$more" ]] || return 0
    KEY="OTHER"
    [[ "$more" == "[" || "$more" == "O" ]] || return 0
    while IFS= read -rsn1 -t 0.1 more 2>/dev/null; do
        case "$more" in
            A) KEY="UP" ;; B) KEY="DOWN" ;; C) KEY="RIGHT" ;; D) KEY="LEFT" ;;
            [0-9\;\[]) continue ;;
        esac
        break
    done
    return 0
}

ui_prompt() {
    local label="$1"
    local default="${2:-}"
    local result tty rc

    if [[ -n "$default" ]]; then
        printf "    ${T_CYAN}❯${T_RESET} %s ${T_WHITE}[%s]${T_RESET}: " "$label" "$default" >&2
    else
        printf "    ${T_CYAN}❯${T_RESET} %s: " "$label" >&2
    fi

    tty=$(stty -g 2>/dev/null) && stty echo 2>/dev/null
    read -r result; rc=$?
    [[ -n "$tty" ]] && stty "$tty" 2>/dev/null
    if (( rc != 0 )) && [[ -z "$result" ]]; then ui_input_closed; fi
    # Arrow keys at a text prompt leave their codes in the line.
    result="${result//$'\x1b'[\[O]?/}"
    echo "${result:-$default}"
}

# pick_index MAX: ask for a list number. Prints the zero-based index.
# Returns 1 on an empty or invalid answer.
pick_index() {
    local max="$1" n
    n=$(ui_prompt "Select #")
    [[ -n "$n" ]] || return 1
    if ! [[ "$n" =~ ^[0-9]{1,6}$ ]] || (( 10#$n < 1 || 10#$n > max )); then
        log_error "Please enter a number from 1 to $max."
        sleep 1
        return 1
    fi
    echo $(( 10#$n - 1 ))
}

ui_confirm() {
    local message="$1"
    printf "    ${T_YELLOW}⚠${T_RESET} %s ${T_DIM}[y/N]${T_RESET} " "$message"
    ui_get_key
    printf "%s\n" "$KEY"
    [[ "$KEY" == "y" || "$KEY" == "Y" ]]
}

ui_wait_key() {
    local message="${1:-Press any key to continue...}"
    printf "\n    ${T_DIM}%s${T_RESET}" "$message"
    ui_get_key
    printf "\n"
}

# Prints the key. Empty output means Enter, or a timeout (time to redraw).
ui_read_key() {
    local timeout=""
    # Only use timeout when Web UI is enabled (for sync updates)
    # CLI-only mode doesn't need polling since there's no Web UI to sync with
    [[ "$(db_get_config web_ui_enabled)" == "true" ]] && timeout=7
    ui_get_key "$timeout"
    [[ $? -eq 2 ]] && ui_input_closed
    printf '%s\n' "$KEY"
}

# Same, but always waits for a key
read_key_static() {
    ui_get_key
    [[ $? -eq 2 ]] && ui_input_closed
    printf '%s\n' "$KEY"
}

# ─── Messages & Logging ───────────────────────────────────────────────────────

log_info() { printf "    ${T_CYAN}ℹ${T_RESET} %s\n" "$1"; }
log_success() { printf "    ${T_GREEN}✓${T_RESET} %s\n" "$1"; }
log_warn() { printf "    ${T_YELLOW}⚠${T_RESET} ${T_YELLOW}%s${T_RESET}\n" "$1"; }
log_error() { printf "    ${T_RED}✗${T_RESET} ${T_RED}%s${T_RESET}\n" "$1" >&2; }
log_step() { printf "    ${T_CYAN}▸${T_RESET} %s\n" "$1"; }

exit_with_error() {
    log_error "$1"
    printf "\n    ${T_RED}Aborted.${T_RESET}\n"
    exit 1
}

# ─── Legacy Compatibility Layer ───────────────────────────────────────────────

show_cursor() { ui_show_cursor; }

section() { printf "\n    ${T_GREEN}${T_BOLD}▸ %s${T_RESET}\n" "$1"; ui_rule; }
menu_option() { ui_menu_item "$@"; }
show_footer() { ui_draw_footer "$@"; }
prompt() { ui_prompt "$@"; }
confirm() { ui_confirm "$@"; }
wait_key() { ui_wait_key "$@"; }
read_key() { ui_read_key; }

# ─── Help Screen ──────────────────────────────────────────────────────────────

show_help_screen() {
    while true; do
        ui_draw_header_mini "Help"
        
        printf "    ${T_CYAN}${T_BOLD}KEYS${T_RESET}\n"
        printf "    ${T_GREEN}↑ ↓ Enter${T_RESET}          Mark a menu line and open it\n"
        printf "    ${T_GREEN}1-9, letters${T_RESET}       Choose the menu item with that key (no Enter)\n"
        printf "    ${T_GREEN}B${T_RESET} or ${T_GREEN}Esc${T_RESET}           Go back\n"
        printf "    ${T_GREEN}P${T_RESET} or ${T_GREEN}/${T_RESET}             Command palette (main menu)\n"
        printf "    ${T_GREEN}Q${T_RESET}                  Quit (main menu)\n\n"
        
        printf "    ${T_CYAN}${T_BOLD}WHERE TO FIND THINGS${T_RESET}\n"
        printf "    ${T_WHITE}Add a device${T_RESET}       Peer Management > 1, or 2 with an end date\n"
        printf "    ${T_WHITE}QR code${T_RESET}            Peer Management > 9\n"
        printf "    ${T_WHITE}Data limits${T_RESET}        Peer Management > 6\n"
        printf "    ${T_WHITE}Backup, restore${T_RESET}    Peer Management > M\n"
        printf "    ${T_WHITE}Open a port${T_RESET}        Security & Access > 1\n"
        printf "    ${T_WHITE}Something broke${T_RESET}    Observability > 3, Install / Repair > 3\n\n"
        
        printf "    ${T_CYAN}${T_BOLD}WEB UI${T_RESET}\n"
        printf "    ${T_WHITE}Address:${T_RESET}           %s, when enabled in the installer\n" "$(get_ui_url)"
        printf "    ${T_WHITE}Login:${T_RESET}             admin, first password in $CRED_FILE\n"
        printf "    ${T_WHITE}Password lost:${T_RESET}     sudo samnet --reset-password\n\n"
        
        printf "    ${T_CYAN}${T_BOLD}PORTS${T_RESET}\n"
        printf "    ${T_WHITE}%s/UDP${T_RESET}          WireGuard. Forward it on your router.\n" "$(get_listen_port)"
        printf "    ${T_WHITE}%-18s${T_RESET} Web UI, if enabled (443 with HTTPS)\n\n" "$(get_ui_port)/TCP"
        
        printf "    ${T_CYAN}${T_BOLD}COMMAND LINE${T_RESET}\n"
        printf "    ${T_WHITE}samnet peer add NAME${T_RESET}   Create a peer without the menu\n"
        printf "    ${T_WHITE}samnet peer qr NAME${T_RESET}    Show its QR code\n"
        printf "    ${T_WHITE}samnet --help${T_RESET}          All commands\n\n"
        
        ui_draw_footer "[B] Back"
        
        local key=$(read_key_static)
        case "$key" in
            b|B|$'\x1b'|q|Q) return ;;
        esac
    done
}

# ─── About Screen ─────────────────────────────────────────────────────────────

show_about_screen() {
    while true; do
        ui_clear
        printf "${T_GREEN}${T_BOLD}"
        cat << 'ABOUT_BANNER'
    ╔══════════════════════════════════════════════════════════════════════╗
    ║  ███████╗ █████╗ ███╗   ███╗███╗   ██╗███████╗████████╗              ║
    ║  ██╔════╝██╔══██╗████╗ ████║████╗  ██║██╔════╝╚══██╔══╝              ║
    ║  ███████╗███████║██╔████╔██║██╔██╗ ██║█████╗     ██║                 ║
    ║  ╚════██║██╔══██║██║╚██╔╝██║██║╚██╗██║██╔══╝     ██║                 ║
    ║  ███████║██║  ██║██║ ╚═╝ ██║██║ ╚████║███████╗   ██║                 ║
    ║  ╚══════╝╚═╝  ╚═╝╚═╝     ╚═╝╚═╝  ╚═══╝╚══════╝   ╚═╝                 ║
    ╚══════════════════════════════════════════════════════════════════════╝
ABOUT_BANNER
        printf "${T_RESET}\n"
        
        printf "    ${T_CYAN}${T_BOLD}WireGuard Orchestrator & Management Platform${T_RESET}\n\n"
        
        printf "    ${T_WHITE}Version:${T_RESET}     ${T_GREEN}${SAMNET_VERSION}${T_RESET}\n"
        printf "    ${T_WHITE}License:${T_RESET}     ${T_DIM}MIT License${T_RESET}\n\n"
        
        printf "    ${T_WHITE}────────────────────────────────────────────────────────${T_RESET}\n\n"
        
        printf "    ${T_DIM}Sets up a WireGuard VPN server and manages its clients from${T_RESET}\n"
        printf "    ${T_DIM}this menu, the command line or an optional web page.${T_RESET}\n\n"
        
        printf "    ${T_WHITE}────────────────────────────────────────────────────────${T_RESET}\n\n"
        
        printf "    ${T_CYAN}${T_BOLD}System Locations:${T_RESET}\n"
        printf "    ${T_WHITE}Program:${T_RESET}       ${T_DIM}$INSTALL_DIR${T_RESET}\n"
        printf "    ${T_WHITE}Clients:${T_RESET}       ${T_DIM}$CLIENT_DIR${T_RESET}\n"
        printf "    ${T_WHITE}Database:${T_RESET}      ${T_DIM}$DB_PATH${T_RESET}\n"
        printf "    ${T_WHITE}WireGuard:${T_RESET}     ${T_DIM}$WG_CONF${T_RESET}\n"
        printf "    ${T_WHITE}Firewall:${T_RESET}      ${T_DIM}/etc/samnet, /etc/samnet-ports.nft${T_RESET}\n"
        printf "    ${T_WHITE}Backups:${T_RESET}       ${T_DIM}$BACKUP_DIR${T_RESET}\n"
        printf "    ${T_WHITE}First login:${T_RESET}   ${T_DIM}$CRED_FILE${T_RESET}\n"
        printf "    ${T_WHITE}Logs:${T_RESET}          ${T_DIM}journalctl -u wg-quick@wg0, docker logs samnet-wg-api${T_RESET}\n\n"
        
        printf "    ${T_GREEN}★${T_RESET} ${T_DIM}Built with love for the self-hosting community${T_RESET}\n"
        printf "    ${T_GREEN}★${T_RESET} ${T_DIM}Powered by WireGuard® - the modern VPN protocol${T_RESET}\n"
        printf "    ${T_GREEN}★${T_RESET} ${T_DIM}100%% Open Source - Audit the code yourself${T_RESET}\n\n"
        
        ui_draw_footer "[B] Back"
        
        local key=$(read_key)
        case "$key" in
            b|B|$'\x1b'|q|Q) return ;;
        esac
    done
}


# ══════════════════════════════════════════════════════════════════════════════
# 3. SECURITY & VALIDATION
# ══════════════════════════════════════════════════════════════════════════════

# Early dependency check - runs BEFORE TUI starts
ensure_early_dependencies() {
    local missing=() need=() cmd rhel=false
    command -v dnf &>/dev/null && ! command -v apt-get &>/dev/null && rhel=true

    for cmd in sqlite3 curl ip wg; do
        command -v "$cmd" &>/dev/null && continue
        missing+=("$cmd")
        case "$cmd:$rhel" in
            sqlite3:true) need+=(sqlite) ;;
            ip:true)      need+=(iproute) ;;
            ip:false)     need+=(iproute2) ;;
            wg:*)         need+=(wireguard-tools) ;;
            *)            need+=("$cmd") ;;
        esac
    done
    [[ ${#missing[@]} -eq 0 ]] && return 0

    echo -e "${T_GREEN}${T_BOLD}[SamNet]${T_RESET} Installing required packages: ${need[*]}"
    if command -v apt-get &>/dev/null; then
        export DEBIAN_FRONTEND=noninteractive
        apt-get -o DPkg::Lock::Timeout=120 update
        apt-get -o DPkg::Lock::Timeout=120 install -y "${need[@]}"
    elif [[ "$rhel" == "true" ]]; then
        # Older RHEL-likes ship wireguard-tools in EPEL only.
        dnf install -y "${need[@]}" || { dnf install -y epel-release; dnf install -y "${need[@]}"; }
    fi

    for cmd in "${missing[@]}"; do
        command -v "$cmd" &>/dev/null || exit_with_error "Could not install: ${need[*]}. Install them by hand and try again."
    done
    log_success "Dependencies installed"
}

check_root() {
    if [[ $EUID -ne 0 ]]; then
        echo -e "${C_RED}ERROR: Must run as root (sudo)${C_RESET}" >&2
        exit 1
    fi
}

sanitize_input() { printf '%s' "${1//\'/\'\'}"; }

validate_key() {
    [[ "$1" =~ ^[a-zA-Z0-9_]+$ ]] || { log_error "Invalid key: $1"; return 1; }
}

# ══════════════════════════════════════════════════════════════════════════════
# 4. DATABASE ENGINE
# ══════════════════════════════════════════════════════════════════════════════

ensure_db_init() {
    mkdir -p "$(dirname "$DB_PATH")" && chmod 700 "$(dirname "$DB_PATH")"
    local is_new=false tables cols spec
    [[ -s "$DB_PATH" ]] || is_new=true
    if [[ "$is_new" == "true" ]]; then log_info "Initializing database schema..."; fi

    # Same tables as services/api/migrations. Safe to run on every start.
    ( umask 077; sqlite3 -batch -cmd ".timeout 5000" "$DB_PATH" ) <<SQL || exit_with_error "Failed to initialize database schema"
CREATE TABLE IF NOT EXISTS system_config (key TEXT PRIMARY KEY, value TEXT);
CREATE TABLE IF NOT EXISTS users (id INTEGER PRIMARY KEY AUTOINCREMENT, username TEXT UNIQUE NOT NULL, password_hash TEXT NOT NULL, role TEXT NOT NULL DEFAULT 'viewer', failed_attempts INTEGER DEFAULT 0, lockout_until DATETIME, created_at DATETIME DEFAULT CURRENT_TIMESTAMP);
CREATE TABLE IF NOT EXISTS sessions (id INTEGER PRIMARY KEY AUTOINCREMENT, token_hash TEXT UNIQUE NOT NULL, user_id INTEGER NOT NULL, created_at DATETIME NOT NULL, expires_at DATETIME NOT NULL);
CREATE TABLE IF NOT EXISTS peers (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT UNIQUE NOT NULL, public_key TEXT UNIQUE NOT NULL, encrypted_private_key TEXT NOT NULL, allowed_ips TEXT NOT NULL, disabled INTEGER DEFAULT 0, disabled_reason TEXT, last_handshake DATETIME, rx_bytes INTEGER DEFAULT 0, tx_bytes INTEGER DEFAULT 0, total_rx_bytes INTEGER DEFAULT 0, total_tx_bytes INTEGER DEFAULT 0, data_limit_gb INTEGER DEFAULT 0, expires_at INTEGER, limit_period TEXT DEFAULT 'total', period_start INTEGER, client_routes TEXT, created_at DATETIME DEFAULT CURRENT_TIMESTAMP);
CREATE TABLE IF NOT EXISTS historical_usage (id INTEGER PRIMARY KEY AUTOINCREMENT, peer_name TEXT NOT NULL, public_key TEXT, rx_bytes INTEGER DEFAULT 0, tx_bytes INTEGER DEFAULT 0, deleted_at DATETIME DEFAULT CURRENT_TIMESTAMP);
CREATE TABLE IF NOT EXISTS audit_logs (id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER, action TEXT NOT NULL, target TEXT, details TEXT, ip_address TEXT, created_at DATETIME DEFAULT CURRENT_TIMESTAMP);
CREATE TABLE IF NOT EXISTS feature_flags (key TEXT PRIMARY KEY, enabled INTEGER DEFAULT 0, config TEXT, updated_at DATETIME DEFAULT CURRENT_TIMESTAMP);
CREATE INDEX IF NOT EXISTS idx_peers_public_key ON peers(public_key);
CREATE INDEX IF NOT EXISTS idx_sessions_token_hash ON sessions(token_hash);
SQL
    chmod 600 "$DB_PATH"

    # Columns that databases from older versions may not have.
    cols=$(db_query "SELECT 'peers.' || name FROM pragma_table_info('peers') UNION ALL SELECT 'audit_logs.' || name FROM pragma_table_info('audit_logs');")
    for spec in "peers total_rx_bytes INTEGER DEFAULT 0" "peers total_tx_bytes INTEGER DEFAULT 0" \
                "peers rx_bytes INTEGER DEFAULT 0" "peers tx_bytes INTEGER DEFAULT 0" \
                "peers data_limit_gb INTEGER DEFAULT 0" "peers disabled INTEGER DEFAULT 0" \
                "peers disabled_reason TEXT" "peers expires_at INTEGER" \
                "peers limit_period TEXT DEFAULT 'total'" "peers period_start INTEGER" "peers client_routes TEXT" "audit_logs ip_address TEXT"; do
        local table="${spec%% *}" def="${spec#* }"
        grep -qx "$table.${def%% *}" <<< "$cols" || db_exec "ALTER TABLE $table ADD COLUMN $def;"
    done
    db_migrate_usage
    if [[ "$is_new" == "true" ]]; then log_success "Database initialized"; fi
    return 0
}

db_query() {
    [[ ! -f "$DB_PATH" ]] && return 1
    command -v sqlite3 &>/dev/null || return 1
    sqlite3 -batch -cmd ".timeout 5000" "$DB_PATH" "$1"
}

# Runs a statement and waits for other writers. Returns 1 when nothing was saved.
db_exec() {
    [[ -f "$DB_PATH" ]] && command -v sqlite3 &>/dev/null || return 1
    local err
    err=$(sqlite3 -batch -bail -cmd ".timeout 5000" "$DB_PATH" "$1" 2>&1 >/dev/null) && return 0
    log_debug "Database: $err"
    return 1
}

db_set_config() {
    validate_key "$1" || return 1
    local safe_value=$(sanitize_input "$2")
    db_exec "INSERT OR REPLACE INTO system_config (key, value) VALUES ('$1', '$safe_value');"
}

db_get_config() {
    validate_key "$1" || return 1
    db_query "SELECT value FROM system_config WHERE key='$1';"
}

get_peer_count() {
    db_query "SELECT COUNT(*) FROM peers;" || echo "0"
}

get_stale_peer_count() {
    db_query "SELECT COUNT(*) FROM peers WHERE disabled=1;" || echo "0"
}

# Get the configured API port (default: 8766)
get_api_port() {
    local port=$(db_get_config "api_port" 2>/dev/null)
    [[ -z "$port" ]] && port="8766"
    echo "$port"
}

# Get the full API base URL
get_api_url() {
    # On Windows/Docker Desktop, host requests appear as Gateway IP, rejected by LocalhostOnly middleware.
    # We must use 'docker exec' for internal ops, but 'curl' for external status checks.
    echo "http://127.0.0.1:$(get_api_port)"
}

# Check if a port is available
is_port_available() {
    local port=$1
    # Use ss with sport filter (more reliable than grep with \s which isn't portable)
    ! ss -Htuln sport = ":$port" 2>/dev/null | grep -q .
}


# Find an available port starting from the given port
find_available_port() {
    local start_port=${1:-8766}
    local max_port=$((start_port + 100))
    
    for (( port=start_port; port < max_port; port++ )); do
        if is_port_available "$port"; then
            echo "$port"
            return 0
        fi
    done
    
    # Fallback to default
    echo "$start_port"
    return 1
}

# IP Address synchronization helpers
ip2int() {
    local a b c d
    IFS=. read -r a b c d <<< "$1"
    a=${a:-0} b=${b:-0} c=${c:-0} d=${d:-0}
    echo "$(( (a << 24) + (b << 16) + (c << 8) + d ))"
}

int2ip() {
    local n=$1
    echo "$(( (n >> 24) & 0xFF )).$(( (n >> 16) & 0xFF )).$(( (n >> 8) & 0xFF )).$(( n & 0xFF ))"
}

# ══════════════════════════════════════════════════════════════════════════════
# 4.2 PEER ENGINE
# ══════════════════════════════════════════════════════════════════════════════
# Every change to a peer goes through these functions. They keep four places in
# step: the database, the client file, wg0.conf and the live interface.
# The API uses the same lock file and the same rules (services/api/internal/wgconf).

readonly WG_LOCK="/etc/wireguard/.samnet.lock"
readonly CLIENT_DIR="$INSTALL_DIR/clients"
readonly FW_UP_SCRIPT="/etc/samnet/firewall.sh"
PEER_ERR=""   # why the last peer_* call failed
PEER_IP=""    # address given by the last peer_add_core

log_debug() { [[ "${SAMNET_DEBUG:-false}" == "true" ]] && printf "    [debug] %s\n" "$1" >&2; return 0; }

# Run a command while holding the lock shared with the API. Safe to nest.
with_lock() {
    if [[ "${SAMNET_LOCKED:-}" == "1" ]]; then "$@"; return; fi
    local fd rc
    mkdir -p /etc/wireguard && chmod 700 /etc/wireguard
    if ! exec {fd}>>"$WG_LOCK"; then PEER_ERR="Cannot open $WG_LOCK"; return 1; fi
    if ! flock -x -w 20 "$fd"; then
        exec {fd}>&-
        PEER_ERR="Another SamNet operation is still running. Try again."
        return 1
    fi
    SAMNET_LOCKED=1
    "$@"; rc=$?
    SAMNET_LOCKED=""
    exec {fd}>&-
    return $rc
}

# ─── Small parsers ────────────────────────────────────────────────────────────

# conf_get FILE KEY: first value of KEY. Keeps the '=' at the end of base64 keys.
conf_get() {
    [[ -f "$1" ]] || return 1
    awk -v k="$2" '
        { l = $0; sub(/#.*/, "", l); p = index(l, "="); if (!p) next
          n = substr(l, 1, p - 1); gsub(/[ \t]/, "", n)
          if (tolower(n) == tolower(k)) { v = substr(l, p + 1); gsub(/^[ \t]+|[ \t\r]+$/, "", v); print v; exit } }' "$1"
}

# conf_ipv4 FILE: first IPv4 address on any Address line, without the mask.
conf_ipv4() {
    [[ -f "$1" ]] || return 1
    awk '{ l = $0; sub(/#.*/, "", l) }
        tolower(l) ~ /^[ \t]*address[ \t]*=/ {
            sub(/^[^=]*=/, "", l); gsub(/[ \t\r]/, "", l); n = split(l, a, ",")
            for (i = 1; i <= n; i++) { sub(/\/.*/, "", a[i]); if (a[i] ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) { print a[i]; exit } } }' "$1"
}

# valid_ipv4 ADDR: four numbers 0-255 without leading zeros.
valid_ipv4() {
    local o='(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])'
    [[ "$1" =~ ^$o\.$o\.$o\.$o$ ]]
}

valid_cidr() {
    local ip="${1%/*}" bits="${1#*/}"
    [[ "$1" == */* ]] && valid_ipv4 "$ip" && [[ "$bits" =~ ^[0-9]{1,2}$ ]] && (( 10#$bits >= 16 && 10#$bits <= 30 ))
}

valid_peer_name() { [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9_-]{0,31}$ ]]; }

# subnet_network CIDR: 10.9.8.20/28 -> 10.9.8.16/28
subnet_network() {
    valid_cidr "$1" || return 1
    local bits=$((10#${1#*/}))
    echo "$(int2ip $(( $(ip2int "${1%/*}") & (0xFFFFFFFF << (32 - bits)) & 0xFFFFFFFF )))/$bits"
}

# subnet_server_ip CIDR: first usable address of the subnet.
subnet_server_ip() {
    local net; net=$(subnet_network "$1") || return 1
    int2ip $(( $(ip2int "${net%/*}") + 1 ))
}

get_subnet_cidr() { known_subnet_cidr || echo "10.100.0.0/24"; }

# The subnet from the database or wg0.conf. Fails when neither has a usable one.
known_subnet_cidr() {
    subnet_network "$(db_get_config "subnet_cidr" 2>/dev/null)" && return 0
    local a
    while read -r a; do subnet_network "$a" && return 0; done < <(conf_addresses "$WG_CONF")
    return 1
}

# conf_addresses FILE: every address of the Address lines, one per line, with mask.
conf_addresses() {
    [[ -f "$1" ]] || return 0
    awk '{ sub(/#.*/, "") }
        tolower($0) ~ /^[ \t]*address[ \t]*=/ {
            sub(/^[^=]*=/, ""); gsub(/[ \t\r]/, ""); n = split($0, a, ",")
            for (i = 1; i <= n; i++) if (a[i] != "") print a[i] }' "$1"
}

# valid_port N: 1-65535 without leading zeros
valid_port() { [[ "$1" =~ ^[1-9][0-9]{0,4}$ ]] && (( $1 <= 65535 )); }

get_listen_port() {
    local port
    for port in "$(db_get_config "listen_port" 2>/dev/null)" "$(conf_get "$WG_CONF" ListenPort)" 51820; do
        valid_port "$port" && { echo "$port"; return 0; }
    done
}

server_public_key() {
    local pub
    if [[ -s /etc/wireguard/privatekey ]]; then
        pub=$(wg pubkey < /etc/wireguard/privatekey 2>/dev/null)
    else
        pub=$(conf_get "$WG_CONF" PrivateKey | wg pubkey 2>/dev/null)
    fi
    [[ -n "$pub" ]] && echo "$pub"
}

# Address that clients dial. Fails when nothing usable is known.
get_endpoint_host() {
    local host; host=$(db_get_config "endpoint_hostname" 2>/dev/null)
    [[ -z "$host" ]] && host=$(db_get_config "wan_ip" 2>/dev/null)
    if [[ -z "$host" ]]; then
        host=$(detect_public_ip) && [[ -n "$host" ]] && db_set_config "wan_ip" "$host"
    fi
    [[ -n "$host" ]] && echo "$host"
}

valid_endpoint_host() {
    valid_ipv4 "$1" && return 0
    [[ "$1" =~ ^[0-9.]+$ ]] && return 1
    [[ "$1" =~ ^([A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?\.)+[A-Za-z]{2,}$ ]]
}

wg_is_up() { command -v wg &>/dev/null && wg show wg0 &>/dev/null; }

# client_files_remove NAME [all]: marker files, and with "all" the config too.
client_files_remove() {
    local base="${CLIENT_DIR:?}/${1:?}.conf"
    rm -f "${base:?}.disabled" "${base:?}.expiry" "${base:?}.limit"
    if [[ "${2:-}" == "all" ]]; then rm -f "${base:?}"; fi
}

# ─── wg0.conf editing ─────────────────────────────────────────────────────────
# Blocks are matched by exact public key. Everything else stays as it is.

# Replace wg0.conf with stdin, atomically. Refuses a file without an interface.
wg_conf_commit() {
    local tmp
    if tmp=$(mktemp /etc/wireguard/.wg0.XXXXXX) && chmod 600 "$tmp" && cat > "$tmp" &&
       [[ -n "$(conf_get "$tmp" PrivateKey)" ]] && mv -f "$tmp" "$WG_CONF"; then return 0; fi
    [[ -z "$tmp" ]] || rm -f "${tmp:?}"
    return 1 # callers set PEER_ERR: in a pipe this runs in a subshell
}

# wg_conf_block PUB [FILE]: the [Peer] block with this key, without blank lines around it.
wg_conf_block() {
    [[ -f "${2:-$WG_CONF}" ]] || return 0
    awk -v pk="$1" '
        function flush(   i) {
            if (hit && !done) { while (n && b[n] ~ /^[ \t\r]*$/) n--; for (i = 1; i <= n; i++) print b[i]; done = 1 }
            n = 0; hit = 0
        }
        /^[ \t]*\[/ { flush() }
        { b[++n] = $0; l = $0; sub(/^[ \t]+/, "", l)
          if (tolower(l) ~ /^publickey[ \t]*=/) { sub(/^[^=]*=[ \t]*/, "", l); sub(/[ \t\r]+$/, "", l); if (l == pk) hit = 1 } }
        END { flush() }' "${2:-$WG_CONF}"
}

# Put wg0.conf back after a later step failed.
wg_conf_restore() { printf '%s\n' "$1" | wg_conf_commit; }

# wg_conf_edit remove PUB | rename PUB NAME | rekey PUB NEWPUB
wg_conf_edit() {
    [[ -f "$WG_CONF" ]] || return 0
    local out
    out=$(awk -v op="$1" -v pk="$2" -v arg="${3:-}" '
        function flush(   i, named) {
            if (n && hit && op == "remove") { n = 0; hit = 0; return }
            for (i = 1; i <= n; i++) {
                if (hit && op == "rename" && !named && b[i] ~ /^[ \t]*#/) { b[i] = "# " arg; named = 1 }
                if (hit && op == "rename" && !named && i == keyline) { print "# " arg; named = 1 }
                if (hit && op == "rekey" && i == keyline) b[i] = "PublicKey = " arg
                print b[i]
            }
            n = 0; hit = 0; keyline = 0
        }
        /^[ \t]*\[/ { flush() }
        {
            b[++n] = $0; l = $0; sub(/^[ \t]+/, "", l)
            if (tolower(l) ~ /^publickey[ \t]*=/) {
                sub(/^[^=]*=[ \t]*/, "", l); sub(/[ \t\r]+$/, "", l)
                if (l == pk) { hit = 1; keyline = n }
            }
        }
        END { flush() }' "$WG_CONF") || return 1
    printf '%s\n' "$out" | wg_conf_commit || { PEER_ERR="Could not save $WG_CONF"; return 1; }
}

wg_conf_add() {
    local name="$1" pub="$2" ip="$3" block="${4:-}"
    [[ -n "$block" ]] || block=$(printf '[Peer]\n# %s\nPublicKey = %s\nAllowedIPs = %s/32' "$name" "$pub" "${ip%%/*}")
    wg_conf_edit remove "$pub" || return 1
    { cat "$WG_CONF"; printf '\n%s\n' "$block"; } | wg_conf_commit || { PEER_ERR="Could not save $WG_CONF"; return 1; }
}

# Rebuild wg0.conf from the database.
# Peers that are not in the database (added by hand) keep their block unchanged.
write_wg_conf() { with_lock _write_wg_conf; }
_write_wg_conf() {
    local out
    out=$(wg_conf_generate) || { PEER_ERR=$(wg_conf_generate 2>&1 >/dev/null); return 1; }
    [[ -f "$WG_CONF" && "$out" == "$(cat "$WG_CONF")" ]] && return 0
    printf '%s\n' "$out" | wg_conf_commit || { PEER_ERR="Could not save $WG_CONF"; return 1; }
}

# The peer blocks of wg0.conf are not what they should be: some are missing, cut off,
# or belong to disabled peers.
wg_conf_peers_differ() {
    local new; new=$(wg_conf_generate 2>/dev/null) || return 1
    ! cmp -s <(sed -n '/^[[:space:]]*\[[Pp]eer\]/,$p' <<< "$new" | grep .) <(sed -n '/^[[:space:]]*\[[Pp][Ee][Ee][Rr]\]/,$p' "$WG_CONF" | grep -v '^[[:space:]]*$')
}

# Prints the whole wg0.conf. Errors go to standard error.
wg_conf_generate() {
    local privkey port cidr addr mtu peers a
    privkey=$(cat /etc/wireguard/privatekey 2>/dev/null)
    [[ -z "$privkey" ]] && privkey=$(conf_get "$WG_CONF" PrivateKey)
    [[ -z "$privkey" ]] && { echo "Server private key is missing" >&2; return 1; }
    port=$(get_listen_port)
    # 1380 is safer than 1420 for most ISPs (PPPoE, tunnels)
    mtu=$(db_get_config "mtu" 2>/dev/null); mtu="${mtu:-1380}"

    if [[ -f "$DB_PATH" ]] && ! peers=$(db_query "SELECT public_key, COALESCE(disabled,0), allowed_ips, name FROM peers ORDER BY id;"); then
        echo "Database cannot be read" >&2; return 1
    fi
    # Guessing the subnet would cut off every existing peer.
    if ! cidr=$(known_subnet_cidr); then
        [[ -z "$peers" ]] || { echo "The subnet is not known, neither from the database nor from $WG_CONF" >&2; return 1; }
        cidr=$(get_subnet_cidr)
    fi
    addr="$(subnet_server_ip "$cidr")/${cidr#*/}"
    # Keep IPv6 addresses and routing options that were added by hand.
    while read -r a; do [[ "$a" == *:* ]] && addr+=", $a"; done < <(conf_addresses "$WG_CONF")

    cat <<CONF
[Interface]
Address = $addr
ListenPort = $port
PrivateKey = $privkey
MTU = $mtu
SaveConfig = false
PostUp = $FW_UP_SCRIPT up || true
PostDown = $FW_UP_SCRIPT down || true
CONF
    for a in Table FwMark; do
        privkey=$(conf_get "$WG_CONF" "$a") && [[ -n "$privkey" ]] && echo "$a = $privkey"
    done
    awk -F'|' -v conf="$WG_CONF" '
        function wgkey(k) { return length(k) == 44 && k ~ /^[A-Za-z0-9+\/]+=$/ }
        # A block that a crash cut off is dropped, or written again from the database.
        function good(   i, a) {
            if (!wgkey(key) || (psk != "" && !wgkey(psk))) return 0
            if (!(key in ip)) {
                n2 = split(ips, one, ",")
                for (i = 1; i <= n2; i++) if (one[i] !~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+(\/[0-9]+)?$/ && one[i] !~ /:/) return 0
                return 1
            }
            if (wgkey(psk)) keep[key] = psk
            a = ip[key]; sub(/\/.*/, "", a)
            return index("," ips "/", "," a "/") > 0
        }
        function flush(   i) {
            while (n && b[n] ~ /^[ \t\r]*$/) n--
            if (n && peer && !(key in off) && good()) {
                print ""
                for (i = 1; i <= n; i++) print b[i]
                seen[key] = 1
            }
            n = 0; peer = 0; key = psk = ips = ""
        }
        NF >= 4 { if ($2 == 1) off[$1] = 1; else { ord[++c] = $1; ip[$1] = $3; nm[$1] = $4 } }
        END {
            while ((getline line < conf) > 0) {
                l = line; gsub(/^[ \t]+|[ \t\r]+$/, "", l)
                if (l ~ /^\[/) { flush(); peer = (tolower(l) == "[peer]") }
                b[++n] = line
                v = l; sub(/^[^=]*=[ \t]*/, "", v)
                if (tolower(l) ~ /^publickey[ \t]*=/) key = v
                if (tolower(l) ~ /^presharedkey[ \t]*=/) psk = v
                if (tolower(l) ~ /^allowedips[ \t]*=/) { gsub(/[ \t]/, "", v); ips = ips (ips == "" ? "" : ",") v }
            }
            flush()
            for (i = 1; i <= c; i++) if (!(ord[i] in seen)) {
                a = ip[ord[i]]; sub(/\/.*/, "", a)
                if (a != "" && ord[i] != "") printf "\n[Peer]\n# %s\nPublicKey = %s\n%sAllowedIPs = %s/32\n", nm[ord[i]], ord[i], (ord[i] in keep) ? "PresharedKey = " keep[ord[i]] "\n" : "", a
            }
        }' <<< "$peers"
}

# Load wg0.conf into the running interface without dropping connected peers.
wg_apply() { with_lock _wg_apply; }
_wg_apply() {
    wg_is_up || return 0
    _usage_collect
    wg syncconf wg0 <(wg-quick strip wg0 2>/dev/null) || { PEER_ERR="WireGuard rejected wg0.conf"; return 1; }
}

# ─── Usage counters ───────────────────────────────────────────────────────────
# total_* = everything counted so far, including the current session.
# rx_bytes/tx_bytes = last raw value read from the interface. WireGuard starts
# again at 0 after a restart, so a smaller value means "new session".

usage_collect() { with_lock _usage_collect; }
_usage_collect() {
    [[ -f "$DB_PATH" ]] && wg_is_up || return 0
    local sql
    sql=$(wg show wg0 transfer 2>/dev/null | awk '
        $1 ~ /^[A-Za-z0-9+\/]+=$/ && $2 ~ /^[0-9]+$/ && $3 ~ /^[0-9]+$/ {
            printf "UPDATE peers SET total_rx_bytes=COALESCE(total_rx_bytes,0)+%s-CASE WHEN %s>=COALESCE(rx_bytes,0) THEN COALESCE(rx_bytes,0) ELSE 0 END, total_tx_bytes=COALESCE(total_tx_bytes,0)+%s-CASE WHEN %s>=COALESCE(tx_bytes,0) THEN COALESCE(tx_bytes,0) ELSE 0 END, rx_bytes=%s, tx_bytes=%s WHERE public_key=\x27%s\x27 AND (COALESCE(rx_bytes,0)<>%s OR COALESCE(tx_bytes,0)<>%s);\n", $2,$2,$3,$3,$2,$3,$1,$2,$3
        }')
    [[ -z "$sql" ]] || db_exec "BEGIN IMMEDIATE; $sql COMMIT;"
}

# Databases from v1.0.4 and older kept the current session outside total_*.
db_migrate_usage() {
    [[ "$(db_get_config usage_v2)" == "1" ]] && return 0
    db_exec "BEGIN IMMEDIATE;
        UPDATE peers SET total_rx_bytes=COALESCE(total_rx_bytes,0)+COALESCE(rx_bytes,0), total_tx_bytes=COALESCE(total_tx_bytes,0)+COALESCE(tx_bytes,0)
        WHERE NOT EXISTS (SELECT 1 FROM system_config WHERE key='usage_v2');
        INSERT OR IGNORE INTO system_config (key, value) VALUES ('usage_v2', '1'); COMMIT;"
}

# Set the used amount of a peer back to zero. Lifts a data-limit block.
peer_usage_reset() { PEER_ERR=""; with_lock _peer_usage_reset "$1"; }
_peer_usage_reset() {
    local n; n=$(sanitize_input "$1")
    _usage_collect
    db_exec "UPDATE peers SET total_rx_bytes=0, total_tx_bytes=0 WHERE name='$n';" || { PEER_ERR="Database is busy"; return 1; }
    _peer_lift_limit "$1"
}

# peer_set_limit NAME GB [total|monthly] (0 = no limit). Without a period it stays as it is.
peer_set_limit() { PEER_ERR=""; with_lock _peer_set_limit "$1" "$2" "${3:-}"; }
_peer_set_limit() {
    local n; n=$(sanitize_input "$1")
    if ! [[ "$2" =~ ^[0-9]{1,6}$ ]]; then PEER_ERR="Limit must be a whole number of GB (0-999999)"; return 1; fi
    [[ "$3" =~ ^(total|monthly)?$ ]] || { PEER_ERR="The period must be total or monthly"; return 1; }
    db_exec "UPDATE peers SET data_limit_gb=$((10#$2)), limit_period=COALESCE(NULLIF('$3',''),limit_period),
        period_start=CASE WHEN '$3' IN ('',COALESCE(limit_period,'')) THEN period_start ELSE $(date +%s) END WHERE name='$n';" || { PEER_ERR="Database is busy"; return 1; }
    _peer_lift_limit "$1"
}

# Start a new month for peers with a monthly limit, on the 1st (UTC, like the API).
# The finished month is kept in historical_usage.
_start_months() {
    local due="limit_period='monthly' AND COALESCE(period_start,0) < CAST(strftime('%s','now','start of month') AS INTEGER)" name
    [[ "$(db_query "SELECT COUNT(*) FROM peers WHERE $due;")" == 0 ]] || db_exec "BEGIN IMMEDIATE;
        INSERT INTO historical_usage (peer_name, public_key, rx_bytes, tx_bytes) SELECT name, public_key, COALESCE(total_rx_bytes,0), COALESCE(total_tx_bytes,0)
            FROM peers WHERE $due AND COALESCE(total_rx_bytes,0)+COALESCE(total_tx_bytes,0) > 0;
        UPDATE peers SET total_rx_bytes=0, total_tx_bytes=0, period_start=CAST(strftime('%s','now') AS INTEGER) WHERE $due; COMMIT;" || return 1
    while IFS= read -r name; do [[ -z "$name" ]] || _peer_lift_limit "$name"; done < <(db_query "SELECT name FROM peers WHERE disabled=1 AND disabled_reason='limit';")
}

# peer_set_expiry NAME EPOCH: when the peer is deleted, 0 = never.
peer_set_expiry() { PEER_ERR=""; with_lock _peer_set_expiry "$1" "$2"; }
_peer_set_expiry() {
    local n now; n=$(sanitize_input "$1"); now=$(date +%s)
    if ! [[ "$2" =~ ^[0-9]{1,12}$ ]] || (( 10#$2 != 0 && (10#$2 <= now || 10#$2 > now + 3650 * 86400) )); then
        PEER_ERR="The expiry must be a time in the next 10 years, or never"; return 1
    fi
    db_exec "UPDATE peers SET expires_at=NULLIF($((10#$2)),0) WHERE name='$n';" || { PEER_ERR="Database is busy"; return 1; }
    rm -f "${CLIENT_DIR:?}/${1:?}.conf.expiry"
    audit_log "PEER_EXPIRY" "$1" "$2"
}

# normalize_routes LIST: what a client sends through the tunnel. Prints nothing for
# everything, else a comma list of networks and the word vpn (the VPN subnet).
normalize_routes() {
    local r out="" ip bits
    for r in $(tr ',A-Z' ' a-z' <<< "$1"); do
        if [[ "$r" != vpn ]]; then
            ip="${r%%/*}"
            if valid_ipv4 "$ip"; then
                [[ "$r" == */* ]] || r="$r/32"; bits="${r#*/}"
                [[ "$bits" =~ ^[0-9]{1,2}$ ]] && (( 10#$bits <= 32 )) || { PEER_ERR="'$r' is not a network"; return 1; }
                bits=$((10#$bits)); [[ $bits -ne 0 ]] || return 0
                r="$(int2ip $(( $(ip2int "$ip") & (0xFFFFFFFF << (32 - bits)) & 0xFFFFFFFF )))/$bits"
            elif [[ "$ip" =~ ^[0-9a-f:]*:[0-9a-f:]*$ && "$ip" != *:::* && ( "$ip" == *::* || "$ip" =~ ^([0-9a-f]{1,4}:){7}[0-9a-f]{1,4}$ ) ]]; then
                [[ "$r" == */* ]] || r="$r/128"
                [[ "${r#*/}" =~ ^[0-9]{1,3}$ ]] && (( 10#${r#*/} <= 128 )) || { PEER_ERR="'$r' is not a network"; return 1; }
            else
                PEER_ERR="'$r' is not a network. Use the form 192.168.1.0/24, or the word vpn"; return 1
            fi
        fi
        [[ ",$out," == *",$r,"* ]] || out+="${out:+,}$r"
    done
    echo "$out"
}

# client_routes LIST: the AllowedIPs value for a client config.
client_routes() {
    [[ -n "$1" ]] || { echo "0.0.0.0/0, ::/0"; return; }
    local out=",$1,"; out="${out/,vpn,/,$(get_subnet_cidr),}"; out="${out#,}"; out="${out%,}"
    echo "${out//,/, }"
}

# Write the routes into an existing client file. Everything else in it stays.
_client_file_routes() {
    local file="$CLIENT_DIR/$1.conf" want tmp; want=$(client_routes "$2")
    [[ -f "$file" && "$(conf_get "$file" AllowedIPs)" != "$want" ]] || return 0
    tmp=$(mktemp "$CLIENT_DIR/.new.XXXXXX") && chmod 600 "$tmp" &&
        awk -v v="$want" 'tolower($0) ~ /^[ \t]*allowedips[ \t]*=/ { if (!d++) print "AllowedIPs = " v; next } { print }' "$file" > "$tmp" &&
        mv -f "$tmp" "$file" && return 0
    [[ -z "$tmp" ]] || rm -f "${tmp:?}"
    PEER_ERR="Cannot write $file"; return 1
}

# peer_set_routes NAME LIST: the device needs the new config afterwards.
peer_set_routes() { PEER_ERR=""; local r; r=$(normalize_routes "$2") || { normalize_routes "$2" >/dev/null; return 1; }; with_lock _peer_set_routes "$1" "$r"; }
_peer_set_routes() {
    local n old; n=$(sanitize_input "$1"); old=$(db_query "SELECT COALESCE(client_routes,'') FROM peers WHERE name='$n';")
    db_exec "UPDATE peers SET client_routes=NULLIF('$2','') WHERE name='$n';" || { PEER_ERR="Database is busy"; return 1; }
    if ! _client_file_routes "$1" "$2"; then db_exec "UPDATE peers SET client_routes=NULLIF('$old','') WHERE name='$n';"; return 1; fi
    audit_log "PEER_ROUTES" "$1" "${2:-all}"
}

_peer_lift_limit() {
    local n; n=$(sanitize_input "$1")
    [[ "$(db_query "SELECT 1 FROM peers WHERE name='$n' AND disabled=1 AND disabled_reason='limit' AND (COALESCE(data_limit_gb,0)=0 OR COALESCE(total_rx_bytes,0)+COALESCE(total_tx_bytes,0) < data_limit_gb*1073741824);")" == "1" ]] || return 0
    _peer_set_enabled "$1" 1
}

# ─── Peer operations ──────────────────────────────────────────────────────────

peer_exists() {
    local n; n=$(sanitize_input "$1")
    [[ -f "$CLIENT_DIR/$1.conf" || -n "$(db_query "SELECT 1 FROM peers WHERE name='$n';" 2>/dev/null)" ]]
}

peer_pubkey() {
    local n pub; n=$(sanitize_input "$1")
    pub=$(db_query "SELECT public_key FROM peers WHERE name='$n';" 2>/dev/null)
    [[ -z "$pub" ]] && pub=$(conf_get "$CLIENT_DIR/$1.conf" PrivateKey | wg pubkey 2>/dev/null)
    [[ -n "$pub" ]] && echo "$pub"
}

# write_client_conf NAME PRIVKEY IP ENDPOINT_HOST
write_client_conf() {
    local name="$1" priv="$2" ip="${3%%/*}" host="$4" mtu dns srv tmp routes
    routes=$(client_routes "$(db_query "SELECT client_routes FROM peers WHERE name='$(sanitize_input "$name")';" 2>/dev/null)")
    mtu=$(db_get_config "mtu" 2>/dev/null); dns=$(db_get_config "dns_server" 2>/dev/null)
    srv=$(server_public_key) || { PEER_ERR="Server public key is missing"; return 1; }
    mkdir -p "$CLIENT_DIR" && chmod 700 "$CLIENT_DIR" || return 1
    tmp=$(mktemp "$CLIENT_DIR/.new.XXXXXX") || { PEER_ERR="Cannot write to $CLIENT_DIR"; return 1; }
    if ! cat > "$tmp" <<CONF || ! chmod 600 "$tmp" || ! mv -f "$tmp" "$CLIENT_DIR/$name.conf"
[Interface]
PrivateKey = $priv
Address = $ip/32
DNS = ${dns:-1.1.1.1, 8.8.8.8}
MTU = ${mtu:-1380}

[Peer]
PublicKey = $srv
AllowedIPs = $routes
Endpoint = $host:$(get_listen_port)
PersistentKeepalive = 25
CONF
    then rm -f "${tmp:?}"; PEER_ERR="Cannot write $CLIENT_DIR/$name.conf"; return 1; fi
}

# db_allocate_ip [REQUESTED]: print a free address, or REQUESTED if it is free.
# REQUESTED: "5", ".5" or a full address. Call it inside with_lock and save the
# peer before releasing the lock, or two creators can get the same address.
db_allocate_ip() {
    local req="${1:-}" cidr net bits server f
    cidr=$(get_subnet_cidr); net="${cidr%/*}"; bits="${cidr#*/}"
    server=$(subnet_server_ip "$cidr")
    req="${req#.}"
    if [[ "$req" =~ ^[0-9]{1,5}$ ]]; then req=$(int2ip $(( $(ip2int "$net") + 10#$req ))); fi
    if [[ -n "$req" ]] && ! valid_ipv4 "$req"; then return 1; fi
    {
        echo "$server/32"
        db_query "SELECT allowed_ips FROM peers;" 2>/dev/null
        wg show wg0 allowed-ips 2>/dev/null | cut -f2-
        awk 'tolower($0) ~ /^[ \t]*allowedips[ \t]*=/ { sub(/^[^=]*=/, ""); print }' "$WG_CONF" 2>/dev/null
        for f in "$CLIENT_DIR"/*.conf; do [[ -e "$f" ]] && conf_ipv4 "$f"; done
    } | tr ', \t' '\n\n\n' | awk -v net="$net" -v bits="$bits" -v req="$req" '
        function num(s,  a) { split(s, a, "."); return ((a[1]*256+a[2])*256+a[3])*256+a[4] }
        function str(n) { return int(n/16777216) "." int(n/65536)%256 "." int(n/256)%256 "." n%256 }
        BEGIN { base = num(net); size = 2^(32-bits); last = base + size - 2 }
        /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+(\/[0-9]+)?$/ {
            split($0, p, "/"); m = (p[2] == "" ? 32 : p[2]); w = 2^(32-m); s = num(p[1]); s -= s % w
            # A route that covers the whole subnet (0.0.0.0/0) does not take single addresses.
            if (w >= size) next
            for (i = s; i < s + w; i++) if (i > base && i <= last) used[i] = 1
        }
        END {
            if (req != "") { r = num(req); if (r > base && r <= last && !(r in used)) { print req; exit 0 } exit 1 }
            for (i = base + 1; i <= last; i++) if (!(i in used)) { print str(i); exit 0 }
            exit 1
        }'
}

# peer_add_core NAME [REQUESTED_IP] [EXPIRES_EPOCH|0] [LIMIT_GB] [total|monthly] [ROUTES]
peer_add_core() {
    local host routes
    PEER_ERR="" PEER_IP=""
    valid_peer_name "$1" || { PEER_ERR="Invalid name. Use letters, numbers, - and _ (max 32)."; return 1; }
    [[ "${5:-total}" =~ ^(total|monthly)$ ]] || { PEER_ERR="The period must be total or monthly"; return 1; }
    routes=$(normalize_routes "${6:-}") || { normalize_routes "${6:-}" >/dev/null; return 1; }
    # Looked up before the lock: it may need the network.
    host=$(get_endpoint_host) || { PEER_ERR="The public address of this server is unknown"; return 1; }
    with_lock _peer_add_core "$1" "${2:-}" "${3:-0}" "${4:-0}" "$host" "${5:-total}" "$routes"
}
_peer_add_core() {
    local name="$1" req="$2" expires="$3" limit="$4" host="$5" period="$6" routes="$7" priv pub ip
    [[ -f "$DB_PATH" ]] || { PEER_ERR="Database is missing"; return 1; }
    [[ -f "$WG_CONF" ]] || { PEER_ERR="WireGuard is not configured yet. Run Install first."; return 1; }
    peer_exists "$name" && { PEER_ERR="Peer '$name' already exists"; return 1; }
    [[ "$expires" =~ ^[0-9]{1,12}$ && "$limit" =~ ^[0-9]{1,6}$ ]] || { PEER_ERR="Invalid expiry or limit"; return 1; }
    if ! ip=$(db_allocate_ip "$req") || [[ -z "$ip" ]]; then
        if [[ -n "$req" ]]; then PEER_ERR="Address '$req' is not free or not in $(get_subnet_cidr)"
        else PEER_ERR="Subnet $(get_subnet_cidr) is full"; fi
        return 1
    fi
    priv=$(wg genkey) && pub=$(wg pubkey <<< "$priv") || { PEER_ERR="Key generation failed"; return 1; }

    # Leftovers of an older peer with this name must not affect the new one.
    client_files_remove "$name"
    # The API stores the encrypted private key later, from the client file.
    if ! db_exec "INSERT INTO peers (name, public_key, encrypted_private_key, allowed_ips, disabled, data_limit_gb, expires_at, limit_period, period_start, client_routes)
        VALUES ('$name', '$pub', '', '$ip/32', 0, $((10#$limit)), NULLIF($((10#$expires)),0), '$period', $(date +%s), NULLIF('$routes',''));"; then
        PEER_ERR="Database error, peer not created"; return 1
    fi
    if ! write_client_conf "$name" "$priv" "$ip" "$host" || ! wg_conf_add "$name" "$pub" "$ip" || { wg_is_up && ! wg set wg0 peer "$pub" allowed-ips "$ip/32"; }; then
        db_exec "DELETE FROM peers WHERE public_key='$pub';"
        wg_conf_edit remove "$pub"; client_files_remove "$name" all
        PEER_ERR="${PEER_ERR:-WireGuard refused the peer}"; return 1
    fi
    audit_log "PEER_CREATED" "$name"
    PEER_IP="$ip"
}

# remove_peer_core NAME [silent]
remove_peer_core() {
    PEER_ERR=""
    if with_lock _remove_peer_core "$1"; then
        [[ "${2:-false}" == "true" ]] || log_success "Peer '$1' removed."
        return 0
    fi
    [[ "${2:-false}" == "true" ]] || log_error "Peer '$1' was not removed: $PEER_ERR"
    return 1
}
_remove_peer_core() {
    local name="$1" n pub saved=""; n=$(sanitize_input "$1")
    [[ -n "$name" && "$name" != */* ]] || { PEER_ERR="Invalid name"; return 1; }
    peer_exists "$name" || { PEER_ERR="Peer '$name' not found"; return 1; }
    pub=$(peer_pubkey "$name")
    _usage_collect
    if [[ -n "$pub" ]]; then
        saved=$(cat "$WG_CONF" 2>/dev/null)
        wg_conf_edit remove "$pub" || return 1
    fi
    if [[ -f "$DB_PATH" ]] && ! db_exec "PRAGMA foreign_keys=ON; BEGIN IMMEDIATE;
        INSERT INTO historical_usage (peer_name, public_key, rx_bytes, tx_bytes) SELECT name, public_key, COALESCE(total_rx_bytes,0), COALESCE(total_tx_bytes,0) FROM peers WHERE name='$n';
        DELETE FROM peers WHERE name='$n'; COMMIT;"; then
        PEER_ERR="Database is busy"
        [[ -z "$saved" ]] || wg_conf_restore "$saved"
        return 1
    fi
    [[ -n "$pub" ]] && wg_is_up && wg set wg0 peer "$pub" remove 2>/dev/null
    client_files_remove "$name" all
    audit_log "PEER_DELETED" "$name"
}

# peer_set_enabled NAME 1|0 [REASON: manual|limit]
peer_set_enabled() { PEER_ERR=""; with_lock _peer_set_enabled "$1" "$2" "${3:-manual}"; }
_peer_set_enabled() {
    local name="$1" on="$2" reason="${3:-manual}" n pub ip dis marker block saved; n=$(sanitize_input "$1")
    IFS='|' read -r pub ip dis < <(db_query "SELECT public_key, allowed_ips, COALESCE(disabled,0) FROM peers WHERE name='$n';")
    ip="${ip%%/*}"; marker="${CLIENT_DIR:?}/${name:?}.conf.disabled"
    [[ -n "$pub" ]] && valid_ipv4 "$ip" || { PEER_ERR="Peer '$name' not found in the database"; return 1; }
    [[ -f "$WG_CONF" ]] || { PEER_ERR="WireGuard is not configured yet. Run Install first."; return 1; }
    saved=$(cat "$WG_CONF")
    if [[ "$on" == "1" ]]; then
        # Its counters start at 0 again, like the ones of a peer that was not on the interface.
        [[ "$dis" != "1" ]] || ! wg_is_up || wg set wg0 peer "$pub" remove 2>/dev/null
        # The marker holds the old block, so a preshared key or extra routes survive.
        block=$(wg_conf_block "$pub"); [[ -n "$block" ]] || block=$(wg_conf_block "$pub" "$marker")
        wg_conf_add "$name" "$pub" "$ip" "$block" && wg_conf_edit rename "$pub" "$name" || { wg_conf_restore "$saved"; return 1; }
        if ! db_exec "UPDATE peers SET disabled=0, disabled_reason=NULL WHERE name='$n';"; then
            PEER_ERR="Database is busy"; wg_conf_restore "$saved"; return 1
        fi
        rm -f "${marker:?}"
        if wg_is_up && ! wg addconf wg0 <(wg_conf_block "$pub"); then PEER_ERR="WireGuard refused the peer"; return 1; fi
        audit_log "PEER_ENABLED" "$name"
    else
        _usage_collect
        block=$(wg_conf_block "$pub")
        wg_conf_edit remove "$pub" || return 1
        if ! db_exec "UPDATE peers SET disabled=1, disabled_reason='$reason', rx_bytes=0, tx_bytes=0 WHERE name='$n';"; then
            PEER_ERR="Database is busy"; wg_conf_restore "$saved"; return 1
        fi
        peer_mark_disabled "$name" "$block"
        wg_is_up && wg set wg0 peer "$pub" remove 2>/dev/null
        audit_log "PEER_DISABLED" "$name"
    fi
    return 0
}

# peer_mark_disabled NAME [BLOCK]: an empty BLOCK keeps what an earlier call saved.
peer_mark_disabled() {
    local f="$CLIENT_DIR/$1.conf.disabled"
    mkdir -p "$CLIENT_DIR"
    ( umask 077; if [[ -n "${2:-}" ]]; then printf '%s\n' "$2" > "$f"; else touch "$f"; fi )
}

peer_rename_core() { PEER_ERR=""; with_lock _peer_rename_core "$1" "$2"; }
_peer_rename_core() {
    local old="$1" new="$2" o pub ext; o=$(sanitize_input "$1")
    valid_peer_name "$new" || { PEER_ERR="Invalid name. Use letters, numbers, - and _ (max 32)."; return 1; }
    [[ "$old" == "$new" ]] && return 0
    peer_exists "$new" && { PEER_ERR="Peer '$new' already exists"; return 1; }
    peer_exists "$old" || { PEER_ERR="Peer '$old' not found"; return 1; }
    pub=$(peer_pubkey "$old")
    if [[ -n "$pub" ]]; then wg_conf_edit rename "$pub" "$new" || return 1; fi
    if ! db_exec "UPDATE peers SET name='$new' WHERE name='$o';"; then
        PEER_ERR="Database is busy"
        [[ -z "$pub" ]] || wg_conf_edit rename "$pub" "$old"
        PEER_ERR="Database is busy"; return 1
    fi
    for ext in "" .disabled .expiry .limit; do
        [[ -f "$CLIENT_DIR/$old.conf$ext" ]] && mv -f "$CLIENT_DIR/$old.conf$ext" "$CLIENT_DIR/$new.conf$ext"
    done
    audit_log "PEER_RENAMED" "$old" "$new"
    return 0
}

# Give a peer new keys. Address, limits, expiry and other client settings stay.
peer_rotate_core() {
    local host; PEER_ERR=""
    host=$(get_endpoint_host) || { PEER_ERR="The public address of this server is unknown"; return 1; }
    with_lock _peer_rotate_core "$1" "$host"
}
_peer_rotate_core() {
    local name="$1" host="$2" n old ip disabled priv pub srv file tmp="" saved; n=$(sanitize_input "$1")
    IFS='|' read -r old ip disabled < <(db_query "SELECT public_key, allowed_ips, COALESCE(disabled,0) FROM peers WHERE name='$n';")
    ip="${ip%%/*}"
    [[ -n "$old" ]] && valid_ipv4 "$ip" || { PEER_ERR="Peer '$name' not found in the database"; return 1; }
    [[ -f "$WG_CONF" ]] || { PEER_ERR="WireGuard is not configured yet. Run Install first."; return 1; }
    priv=$(wg genkey) && pub=$(wg pubkey <<< "$priv") || { PEER_ERR="Key generation failed"; return 1; }
    srv=$(server_public_key) || { PEER_ERR="Server public key is missing"; return 1; }
    file="$CLIENT_DIR/$name.conf"

    # The new client file is prepared first and put in place last.
    if [[ -n "$(conf_get "$file" PrivateKey)" ]]; then
        tmp=$(mktemp "$CLIENT_DIR/.new.XXXXXX") && chmod 600 "$tmp" &&
            awk -v k="$priv" -v s="$srv" -v e="$host:$(get_listen_port)" '
                tolower($0) ~ /^[ \t]*privatekey[ \t]*=/ { print "PrivateKey = " k; next }
                tolower($0) ~ /^[ \t]*publickey[ \t]*=/ { print "PublicKey = " s; next }
                tolower($0) ~ /^[ \t]*endpoint[ \t]*=/ { print "Endpoint = " e; next } { print }' "$file" > "$tmp" ||
            { [[ -z "$tmp" ]] || rm -f "${tmp:?}"; PEER_ERR="Cannot write to $CLIENT_DIR"; return 1; }
    fi
    _usage_collect
    saved=$(cat "$WG_CONF")
    if ! wg_conf_edit rekey "$old" "$pub"; then [[ -z "$tmp" ]] || rm -f "${tmp:?}"; return 1; fi
    if ! db_exec "UPDATE peers SET public_key='$pub', encrypted_private_key='', rx_bytes=0, tx_bytes=0 WHERE name='$n';"; then
        PEER_ERR="Database is busy"; wg_conf_restore "$saved"
        [[ -z "$tmp" ]] || rm -f "${tmp:?}"
        return 1
    fi
    if ! if [[ -n "$tmp" ]]; then mv -f "$tmp" "$file"; else write_client_conf "$name" "$priv" "$ip" "$host"; fi; then
        # Without the file nobody has the new key. The old one stays valid.
        db_exec "UPDATE peers SET public_key='$old' WHERE name='$n';"
        PEER_ERR="Cannot write $file"; wg_conf_restore "$saved"
        return 1
    fi
    if [[ "$disabled" == "1" ]]; then
        [[ ! -s "$file.disabled" ]] || sed -i "s|${old}|${pub}|" "$file.disabled"
    elif wg_is_up; then
        wg set wg0 peer "$old" remove 2>/dev/null
        _wg_apply || return 1
    fi
    audit_log "PEER_KEYS_ROTATED" "$name"
}

# audit_log ACTION TARGET [DETAILS]: never blocks the operation itself.
audit_log() {
    db_exec "INSERT INTO audit_logs (action, target, details) VALUES ('$(sanitize_input "$1")', '$(sanitize_input "$2")', '$(sanitize_input "${3:-CLI}")');" || true
}

# ─── Listing ──────────────────────────────────────────────────────────────────

# One line per peer: NAME|IP/MASK|DB or FILE|STATUS
# STATUS: ONLINE (handshake in the last 3 minutes), IDLE, DISABLED, OVER LIMIT
scan_peers() {
    local mask now f n; mask=$(get_subnet_cidr); mask="${mask#*/}"; now=$(date +%s)
    {
        wg show wg0 latest-handshakes 2>/dev/null | awk '{ print "H|" $1 "|" $2 }'
        db_query "SELECT 'D', name, allowed_ips, COALESCE(disabled,0), COALESCE(disabled_reason,''), public_key FROM peers;" 2>/dev/null
        for f in "$CLIENT_DIR"/*.conf; do
            [[ -e "$f" ]] || continue
            n="${f##*/}"; echo "F|${n%.conf}|$f"
        done
    } | awk -F'|' -v now="$now" -v mask="$mask" '
        $1 == "H" { hs[$2] = $3 }
        $1 == "D" {
            seen[$2] = 1; ip = $3; sub(/\/.*/, "", ip); st = "IDLE"
            if ($4 == 1) st = ($5 == "limit") ? "OVER LIMIT" : "DISABLED"
            else if (hs[$6] > 0 && now - hs[$6] < 180) st = "ONLINE"
            print $2 "|" ip "/" mask "|DB|" st
        }
        $1 == "F" && !($2 in seen) {
            ip = "Unknown"
            while ((getline l < $3) > 0) if (tolower(l) ~ /^[ \t]*address[ \t]*=/) { sub(/^[^=]*=[ \t]*/, "", l); sub(/[\/,].*/, "", l); ip = l "/" mask; break }
            close($3); print $2 "|" ip "|FILE|IDLE"
        }' | sort -t'|' -k1,1
}

# ─── Reconcile ────────────────────────────────────────────────────────────────

# Bring files, database, wg0.conf and the interface back in step.
# Never deletes a client file or a peer because its counterpart is missing.
reconcile_db_with_files() { with_lock _reconcile_db_with_files; }
_reconcile_db_with_files() {
    [[ -f "$DB_PATH" ]] || return 0
    mkdir -p "$CLIENT_DIR"
    db_migrate_usage
    # Broken rows from old versions; they could never carry traffic.
    db_exec "DELETE FROM peers WHERE allowed_ips LIKE '/%' OR allowed_ips LIKE '0.0.0.0%' OR public_key='';"

    declare -A row=()
    local name dis enc exp conf priv pub ip v host now block; now=$(date +%s)
    while IFS='|' read -r name dis enc exp; do
        [[ -n "$name" ]] && row["$name"]="$dis|$enc|$exp"
    done < <(db_query "SELECT name, COALESCE(disabled,0), length(COALESCE(encrypted_private_key,''))>0, COALESCE(expires_at,'') FROM peers;")

    # Client files that the database does not know (copied in by hand, or DB lost).
    # An old file must not give access again, so they are enabled only if wg0.conf
    # still has them, or if nothing else is left to rebuild the server from.
    local lost=0
    [[ ${#row[@]} -gt 0 ]] || grep -qi '^[[:space:]]*\[peer\]' "$WG_CONF" 2>/dev/null || lost=1
    for conf in "$CLIENT_DIR"/*.conf; do
        [[ -e "$conf" ]] || continue
        name="${conf##*/}"; name="${name%.conf}"
        [[ -n "${row[$name]:-}" ]] && continue
        priv=$(conf_get "$conf" PrivateKey); ip=$(conf_ipv4 "$conf")
        pub=$(wg pubkey <<< "$priv" 2>/dev/null)
        if ! [[ "$name" =~ ^[A-Za-z0-9_-]+$ ]] || [[ -z "$pub" ]] || ! valid_ipv4 "$ip"; then
            log_warn "Skipped $conf: not a usable IPv4 client config. The file was not changed."
            continue
        fi
        dis=1; [[ $lost -eq 1 || -n "$(wg_conf_block "$pub")" ]] && [[ ! -f "$conf.disabled" ]] && dis=0
        db_exec "INSERT OR IGNORE INTO peers (name, public_key, encrypted_private_key, allowed_ips, disabled) VALUES ('$name', '$pub', '', '$ip/32', $dis);"
        row["$name"]="$dis|0|"
    done

    for name in "${!row[@]}"; do
        IFS='|' read -r dis enc exp <<< "${row[$name]}"
        conf="$CLIENT_DIR/$name.conf"
        # Old versions wrote the expiry of temporary peers only to this file.
        if [[ -z "$exp" && -f "$conf.expiry" ]]; then
            v=$(head -c 20 "$conf.expiry" | tr -cd '0-9')
            (( ${v:-0} > now + 60 )) && db_exec "UPDATE peers SET expires_at=$v WHERE name='$(sanitize_input "$name")' AND expires_at IS NULL;"
        fi
        if [[ "$dis" == "1" ]]; then
            block=$(wg_conf_block "$(peer_pubkey "$name")")
            [[ -z "$block" && -f "$conf.disabled" ]] || peer_mark_disabled "$name" "$block"
        elif [[ -f "$conf.disabled" ]]; then
            rm -f "${conf:?}.disabled"
        fi
        if [[ ! -f "$conf" && "$enc" == "1" ]]; then
            # No network lookup here: the lock is held.
            host=$(db_query "SELECT value FROM system_config WHERE key IN ('endpoint_hostname','wan_ip') AND value<>'' ORDER BY key LIMIT 1;")
            if [[ -n "$host" ]] && priv=$(decrypt_peer_key "$(db_query "SELECT encrypted_private_key FROM peers WHERE name='$(sanitize_input "$name")';")"); then
                write_client_conf "$name" "$priv" "$(db_query "SELECT allowed_ips FROM peers WHERE name='$(sanitize_input "$name")';")" "$host"
            fi
        fi
    done

    # Client files that name the VPN subnet follow a changed subnet.
    while IFS='|' read -r name v; do [[ -z "$name" ]] || _client_file_routes "$name" "$v"; done < <(db_query "SELECT name, client_routes FROM peers WHERE ','||client_routes||',' LIKE '%,vpn,%';")

    [[ -f "$WG_CONF" ]] || return 0
    # Heals wg0.conf files that older versions or a crash damaged.
    if wg_conf_peers_differ; then
        cp -p "$WG_CONF" "$WG_CONF.bak" && _write_wg_conf && _wg_apply
    fi
}

# ══════════════════════════════════════════════════════════════════════════════
# 5. SYSTEM INFO HELPERS
# ══════════════════════════════════════════════════════════════════════════════

get_cpu_usage() { top -bn1 2>/dev/null | grep "Cpu(s)" | awk '{print $2}' | cut -d'%' -f1 || echo "N/A"; }
get_mem_usage() { free 2>/dev/null | awk '/Mem:/ {printf "%.0f%%", $3/$2 * 100}' || echo "N/A"; }
# ══════════════════════════════════════════════════════════════════════════════
# 5.5 AUTO-UPDATE SYSTEM
# ══════════════════════════════════════════════════════════════════════════════

# Branch to update from: the one this copy was installed from, unless overridden.
update_branch() {
    local b="${SAMNET_BRANCH:-}"
    [[ -z "$b" ]] && b=$(sed -n 's#^ref: refs/heads/##p' "$INSTALL_DIR/.git/HEAD" 2>/dev/null)
    echo "${b:-main}"
}

get_remote_version() {
    # Fetch just the version line from remote script (timeout 10s)
    # Streams through grep to avoid loading entire file into memory
    curl -fsSL --max-time 10 "$REPO_RAW_URL/$(update_branch)/samnet.sh" 2>/dev/null | \
        grep -m1 'readonly SAMNET_VERSION=' | cut -d'"' -f2 | grep .
}

version_compare() {
    # Returns: 0 if $1 > $2, 1 if equal, 2 if $1 < $2
    # A suffix (1.0.4-beta) and a leading "v" are ignored; 1.0 equals 1.0.0
    local IFS=. i n1 n2
    local v1="${1#v}" v2="${2#v}"
    local v1_arr=(${v1%%-*}) v2_arr=(${v2%%-*})

    for ((i=0; i < ${#v1_arr[@]} || i < ${#v2_arr[@]}; i++)); do
        n1="${v1_arr[i]:-0}"; n1="${n1%%[^0-9]*}"
        n2="${v2_arr[i]:-0}"; n2="${n2%%[^0-9]*}"
        ((10#${n1:-0} > 10#${n2:-0})) && return 0
        ((10#${n1:-0} < 10#${n2:-0})) && return 2
    done
    return 1
}

do_update() {
    local remote_version cmp branch backup installer tmp=""
    ui_draw_header_mini "System Update"
    log_info "Checking for updates..."

    if ! remote_version=$(get_remote_version); then
        log_error "Cannot read the latest version from GitHub. Check your internet connection."
        return 1
    fi

    echo ""
    echo "  Current version: ${T_CYAN}v${SAMNET_VERSION}${T_RESET}"
    echo "  Latest version:  ${T_GREEN}v${remote_version}${T_RESET}"
    echo ""

    version_compare "$remote_version" "$SAMNET_VERSION"
    cmp=$?
    if [[ $cmp -eq 1 ]]; then
        log_success "You are running the latest version!"
        return 0
    elif [[ $cmp -eq 2 ]]; then
        log_warn "Local version is newer than remote (dev build?)"
        return 0
    fi

    echo "  ${T_DIM}Your data will be preserved:${T_RESET}"
    echo "  ${T_DIM}  ✓ WireGuard configs  ✓ Peers & clients${T_RESET}"
    echo "  ${T_DIM}  ✓ Database settings  ✓ Firewall rules${T_RESET}"
    echo ""
    if ! ui_confirm "Apply update now?"; then
        log_info "Update cancelled."
        return 0
    fi

    backup="/root/samnet-backups/samnet.sh-$SAMNET_VERSION"
    ( umask 077; mkdir -p "${backup%/*}" && cp "$0" "$backup" ) 2>/dev/null || backup=""

    # install.sh replaces the program files and never touches clients/.
    branch=$(update_branch)
    installer="$INSTALL_DIR/install.sh"
    if ! grep -q -- '--download-only' "$installer" 2>/dev/null; then
        tmp=$(mktemp) && EXIT_CLEANUP+=("$tmp") && installer="$tmp"
        if ! curl -fsSL --max-time 30 "$REPO_RAW_URL/$branch/install.sh" -o "$tmp" || ! grep -q -- '--download-only' "$tmp"; then
            log_error "Download failed. Nothing was changed."
            return 1
        fi
    fi
    if ! bash "$installer" --download-only --branch "$branch" </dev/null; then
        log_error "Update failed. You are still on v${SAMNET_VERSION}."
        return 1
    fi

    if [[ -n "$backup" ]]; then echo "  ${T_DIM}Previous script saved: $backup${T_RESET}"; fi
    on_exit; EXIT_CLEANUP=()  # exec does not run the EXIT trap
    SAMNET_POST_UPDATE=1 exec "$INSTALL_DIR/samnet.sh"
}

# ─── After an update ──────────────────────────────────────────────────────────

# One real file: /opt/samnet/samnet.sh. v1.0.4 ran a second copy (/opt/samnet/samnet)
# that updates never reached; it becomes a link.
install_self() {
    local me tmp target="$INSTALL_DIR/samnet.sh"
    me=$(realpath "$0" 2>/dev/null)
    mkdir -p "$INSTALL_DIR" || return 1
    if [[ "$me" != "$target" ]] && { [[ "$me" != "$INSTALL_DIR/samnet" ]] || [[ ! -f "$target" ]]; }; then
        [[ -f "$me" ]] && tmp=$(mktemp "$INSTALL_DIR/.samnet.XXXXXX") || return 1
        cp "$me" "$tmp" && mv -f "$tmp" "$target" || { rm -f "${tmp:?}"; return 1; }
    fi
    chmod 755 "$target" || return 1
    if [[ "$(readlink "$INSTALL_DIR/samnet")" != "samnet.sh" ]]; then ln -sfn samnet.sh "$INSTALL_DIR/samnet" || return 1; fi
    if [[ "$(readlink /usr/local/bin/samnet)" != "$target" ]]; then ln -sfn "$target" /usr/local/bin/samnet || return 1; fi
}

# Older versions could start the API with a wrong clients folder. Copy the configs
# of known peers from there. Must run before the old container is removed.
rescue_client_files() {
    local src name
    src=$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/opt/samnet/clients"}}{{.Source}}{{end}}{{end}}' samnet-wg-api 2>/dev/null)
    [[ -d "$src" && "$(realpath "$src")" != "$(realpath -m "$CLIENT_DIR")" ]] || return 0
    ( umask 077; mkdir -p "$CLIENT_DIR" )
    while IFS= read -r name; do
        if [[ -f "$src/$name.conf" && ! -e "$CLIENT_DIR/$name.conf" ]]; then
            cp -p "$src/$name.conf" "$CLIENT_DIR/" && log_info "Recovered client config '$name' from $src"
        fi
    done < <(db_query "SELECT name FROM peers;")
}

services_hash() {
    ( cd "$INSTALL_DIR/services" 2>/dev/null && find . -type f -print0 | sort -z | xargs -0 sha256sum | sha256sum | cut -c1-64 )
}

# Containers run and were built from an older services/ folder.
services_outdated() {
    local built
    [[ -d "$INSTALL_DIR/services" ]] && docker container inspect samnet-wg-api &>/dev/null || return 1
    [[ "$1" != "$(db_get_config services_built)" ]] || return 1
    # The updater of v1.0.4 started the API outside the host network, where it cannot reach wg0.
    [[ "$(docker inspect -f '{{.HostConfig.NetworkMode}}' samnet-wg-api 2>/dev/null)" == "host" ]] || return 0
    built=$(docker image inspect -f '{{.Created}}' samnet-wg/api:latest 2>/dev/null) || return 0
    [[ -n "$(find "$INSTALL_DIR/services" -type f -newermt "$built" -print -quit 2>/dev/null)" ]]
}

# Brings the installed system in step with this script. Runs once per changed script,
# however it got here: our updater, install.sh, git pull, or the updater of v1.0.4.
post_update() {
    local rev services rc=0
    [[ "$(realpath "$0" 2>/dev/null)" == "$INSTALL_DIR/samnet.sh" ]] || return 0
    [[ -f "$WG_CONF" && -f "$DB_PATH" ]] && command -v sqlite3 &>/dev/null || return 0

    rev=$(sha256sum "$INSTALL_DIR/samnet.sh" | cut -c1-64)
    services=$(services_hash)
    if [[ "$(db_get_config script_applied)" == "$rev" ]] && ! services_outdated "$services"; then return 0; fi

    # ensure_db_init ends the program on a damaged database; the menu can repair it.
    if [[ "$(sqlite3 -batch -cmd ".timeout 5000" "$DB_PATH" "PRAGMA quick_check(1);" 2>/dev/null)" != "ok" ]]; then
        log_error "The update is not applied yet: the database cannot be read. Run 'samnet' and choose Repair."
        return 1
    fi

    log_step "Applying v${SAMNET_VERSION} to this system..."
    install_self || rc=1
    ensure_db_init
    rescue_client_files
    ensure_system_integration || rc=1
    if services_outdated "$services"; then
        log_step "Updating the Web UI and API containers (this may take a few minutes)..."
        rebuild_docker || { rc=1; log_warn "Containers were not updated. Try again with: samnet --rebuild"; }
    fi
    # Recorded even after a failure: the messages say what to do, and a broken
    # build must not start again on every launch.
    db_set_config services_built "$services"
    db_set_config script_applied "$rev"
    if [[ $rc -eq 0 ]]; then log_success "SamNet-WG v${SAMNET_VERSION} is active."; fi
    return $rc
}

check_for_updates_silent() {
    # Background check for updates (non-blocking)
    # Called on TUI startup, shows notification if update available
    local remote_version
    remote_version=$(get_remote_version) || return 0
    version_compare "$remote_version" "$SAMNET_VERSION" || return 0
    echo "  ${T_YELLOW}●${T_RESET} Update        ${T_YELLOW}v${remote_version} available (run: samnet --update)${T_RESET}"
}

# ══════════════════════════════════════════════════════════════════════════════
# 6. CORE INFRASTRUCTURE ENGINE
# ══════════════════════════════════════════════════════════════════════════════

# debian | rhel | "" (not supported)
os_family() {
    local ids
    ids=$( . /etc/os-release 2>/dev/null && echo " ${ID:-} ${ID_LIKE:-} " )
    case "$ids" in
        *" debian "*|*" ubuntu "*|*" raspbian "*) echo debian ;;
        *" rhel "*|*" fedora "*|*" centos "*|*" rocky "*|*" almalinux "*) echo rhel ;;
    esac
}

# pkg_install PACKAGE...: shows the package manager's own error when it fails.
pkg_install() {
    local log rc; log=$(mktemp) || return 1
    log_info "Installing packages: $*"
    if [[ "$(os_family)" == "debian" ]]; then
        # Fresh servers often run unattended-upgrades, so wait for the dpkg lock.
        if [[ "${PKG_LISTS_FRESH:-}" != "1" ]]; then
            if timeout 300 apt-get -o DPkg::Lock::Timeout=180 update -qq </dev/null >"$log" 2>&1; then PKG_LISTS_FRESH=1
            else log_warn "apt-get update failed, trying with the old package lists: $(tail -n 1 "$log")"; fi
        fi
        DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1 \
            apt-get -o DPkg::Lock::Timeout=180 install -y -qq "$@" </dev/null >"$log" 2>&1; rc=$?
    else
        dnf install -y -q "$@" </dev/null >"$log" 2>&1; rc=$?
    fi
    if [[ $rc -ne 0 ]]; then
        log_error "Could not install: $*"
        tail -n 6 "$log" | sed 's/^/      /' >&2
    fi
    rm -f "${log:?}"
    return $rc
}

# ensure_dependencies [true]: installs what is missing, with "true" also Docker.
# Returns 1 when something is still missing that is really needed.
ensure_dependencies() {
    local family spec cmd deb rpm need=() cmds=()
    family=$(os_family)
    if [[ -z "$family" ]]; then
        log_error "This Linux distribution is not supported. SamNet-WG needs a Debian, Ubuntu, RHEL, Rocky, Alma, CentOS or Fedora system."
        return 1
    fi
    for spec in sqlite3:sqlite3:sqlite curl:curl:curl wg:wireguard-tools:wireguard-tools nft:nftables:nftables \
                iptables:iptables:iptables-nft ip:iproute2:iproute ss:iproute2:iproute awk:gawk:gawk flock:util-linux:util-linux; do
        IFS=: read -r cmd deb rpm <<< "$spec"
        command -v "$cmd" &>/dev/null && continue
        cmds+=("$cmd")
        if [[ "$family" == "debian" ]]; then need+=("$deb"); else need+=("$rpm"); fi
    done
    if [[ "$family" == "rhel" ]] && ! command -v qrencode &>/dev/null && ! grep -qi '^ID="\?fedora' /etc/os-release && ! rpm -q epel-release &>/dev/null; then
        # qrencode (and wireguard-tools on some releases) is in EPEL.
        pkg_install epel-release 2>/dev/null || \
            pkg_install "https://dl.fedoraproject.org/pub/epel/epel-release-latest-$(rpm -E %rhel).noarch.rpm" || \
            log_warn "EPEL repository is not available. QR codes may be missing."
    fi
    if [[ ${#need[@]} -gt 0 ]]; then
        pkg_install "${need[@]}"
        hash -r
        for cmd in "${cmds[@]}"; do
            if ! command -v "$cmd" &>/dev/null; then
                log_error "The command '$cmd' is still missing, so the VPN cannot be set up. Install it by hand and run this again."
                return 1
            fi
        done
    fi
    command -v qrencode &>/dev/null || pkg_install qrencode || log_warn "qrencode is missing: QR codes cannot be shown."
    command -v openssl &>/dev/null || pkg_install openssl || log_warn "openssl is missing: no login for the Web UI can be made."
    if [[ ! -d /etc/cron.d ]] || ! { command -v cron || command -v crond; } &>/dev/null; then
        if [[ "$family" == "debian" ]]; then pkg_install cron; else pkg_install cronie; fi || \
            log_warn "No cron service: expiry dates and data limits work only while the API runs."
    fi
    [[ "${1:-}" != "true" ]] || ensure_docker
}

# Docker is needed for the API and the Web UI, not for the VPN.
ensure_docker() {
    local id i
    if command -v docker &>/dev/null && docker --version 2>/dev/null | grep -qi podman; then
        log_warn "The 'docker' command here is Podman, which is not supported."
        return 1
    fi
    if ! command -v docker &>/dev/null; then
        if [[ "$(os_family)" == "debian" ]]; then
            pkg_install docker.io || return 1
        else
            id=$( . /etc/os-release; echo "$ID" ); [[ "$id" == "fedora" || "$id" == "rhel" ]] || id=centos
            if ! curl -fsSL --max-time 30 "https://download.docker.com/linux/$id/docker-ce.repo" -o /etc/yum.repos.d/docker-ce.repo; then
                rm -f /etc/yum.repos.d/docker-ce.repo
                log_warn "Cannot reach download.docker.com to install Docker."
                return 1
            fi
            pkg_install docker-ce docker-ce-cli containerd.io docker-buildx-plugin || return 1
        fi
        hash -r
    fi
    docker info &>/dev/null && return 0
    systemctl enable --now docker >/dev/null 2>&1
    for ((i = 0; i < 30; i++)); do docker info &>/dev/null && return 0; sleep 1; done
    log_warn "Docker is installed but does not answer: $(docker info 2>&1 | grep -iE 'error|cannot' | head -n 1)"
    return 1
}

# Decrypts a stored peer key. Only the API binary can do this (AES-GCM).
decrypt_peer_key() {
    local priv
    [[ -n "$1" ]] && command -v docker &>/dev/null || return 1
    priv=$(docker exec samnet-wg-api /home/samnet/api -decrypt "$1" 2>/dev/null) || return 1
    [[ "$priv" =~ ^[A-Za-z0-9+/]{43}=$ ]] && echo "$priv"
}


# Copies the files an install changes, so that a failed one can be undone.
snapshot_install() {
    INSTALL_SNAP=$(mktemp -d /root/.samnet-snap.XXXXXX) || return 1
    local f
    for f in /etc/wireguard/wg0.conf /etc/wireguard/privatekey /etc/wireguard/publickey "$FW_PORTS_FILE" "$FW_UP_SCRIPT"; do
        [[ -f "$f" ]] && { cp -p "$f" "$INSTALL_SNAP/" || return 1; }
    done
    return 0
}

# rollback_install REASON: put back WireGuard and the firewall as they were before.
rollback_install() {
    log_error "Installation stopped: ${1:-unknown reason}"
    [[ -d "${INSTALL_SNAP:-}" ]] || return 0
    log_warn "Putting back the previous WireGuard and firewall state..."
    local f name
    [[ -f "$INSTALL_SNAP/firewall.sh" || ! -x "$FW_UP_SCRIPT" ]] || "$FW_UP_SCRIPT" down
    for f in /etc/wireguard/wg0.conf /etc/wireguard/privatekey /etc/wireguard/publickey "$FW_PORTS_FILE" "$FW_UP_SCRIPT"; do
        name="${f##*/}"
        if [[ -f "$INSTALL_SNAP/$name" ]]; then cp -p "$INSTALL_SNAP/$name" "$f"; else rm -f "${f:?}"; fi
    done
    if [[ -f "$INSTALL_SNAP/$FW_PORTS_NAME" ]]; then
        # Files from old versions do not empty the table first.
        { printf 'table inet samnet-ports {}\ndelete table inet samnet-ports\n'; cat "$FW_PORTS_FILE"; } | nft -f - 2>/dev/null
    else
        nft delete table inet samnet-ports 2>/dev/null
    fi
    if [[ -f "$INSTALL_SNAP/wg0.conf" ]]; then
        if wg_is_up; then wg_apply; else systemctl start wg-quick@wg0 2>/dev/null; fi
    else
        systemctl disable --now wg-quick@wg0 >/dev/null 2>&1
        nft delete table ip samnet-nat 2>/dev/null
    fi
    rm -rf "${INSTALL_SNAP:?}"; INSTALL_SNAP=""
    return 0
}

gen_server_keys() {
    local priv
    mkdir -p /etc/wireguard && chmod 700 /etc/wireguard || return 1
    if [[ ! -s /etc/wireguard/privatekey ]]; then
        priv=$(wg genkey) && [[ -n "$priv" ]] || { log_error "wg genkey failed"; return 1; }
        ( umask 077; printf '%s\n' "$priv" > /etc/wireguard/privatekey ) || { log_error "Cannot write /etc/wireguard/privatekey"; return 1; }
        log_success "Server keys generated"
    fi
    chmod 600 /etc/wireguard/privatekey
    if ! wg pubkey < /etc/wireguard/privatekey > /etc/wireguard/publickey 2>/dev/null; then
        log_error "/etc/wireguard/privatekey does not contain a valid key"
        return 1
    fi
}

# True when this tool wrote wg0.conf.
wg_conf_is_ours() { grep -qsE '^[[:space:]]*PostUp[[:space:]]*=.*/etc/samnet/' "$WG_CONF"; }

# A wg0.conf that somebody made by hand can be taken over only if clients notice
# nothing. Prints the reason and returns 1 when that is not possible.
check_handmade_conf() {
    [[ -f "$WG_CONF" ]] && ! wg_conf_is_ours || return 0
    local addr
    if [[ -z "$(conf_get "$WG_CONF" PrivateKey | wg pubkey 2>/dev/null)" ]]; then
        log_error "$WG_CONF exists but has no valid PrivateKey line."
        return 1
    fi
    if [[ -z "$(conf_get "$WG_CONF" ListenPort)" && -n "$(conf_get "$WG_CONF" Endpoint)" ]]; then
        log_error "wg0 on this machine is a VPN client, not a server. Rename it first, for example to wg1."
        return 1
    fi
    addr=$(conf_get "$WG_CONF" Address)
    if ! valid_cidr "$addr" || [[ "${addr%/*}" != "$(subnet_server_ip "$addr")" ]]; then
        log_error "$WG_CONF uses 'Address = $addr'. SamNet-WG needs one IPv4 address that is the first one of a /16 to /30 network, like 10.8.0.1/24."
        return 1
    fi
}

# Take the key of a hand-made wg0.conf. Its peers stay in the file as they are.
adopt_handmade_conf() {
    [[ -f "$WG_CONF" ]] && ! wg_conf_is_ours || return 0
    local priv
    priv=$(conf_get "$WG_CONF" PrivateKey)
    [[ -f "$WG_CONF.before-samnet" ]] || cp -p "$WG_CONF" "$WG_CONF.before-samnet" || { log_error "Cannot back up $WG_CONF"; return 1; }
    chmod 600 "$WG_CONF.before-samnet"
    if [[ -s /etc/wireguard/privatekey && "$(cat /etc/wireguard/privatekey)" != "$priv" ]]; then
        cp -p /etc/wireguard/privatekey /etc/wireguard/privatekey.before-samnet || return 1
    fi
    ( umask 077; printf '%s\n' "$priv" > /etc/wireguard/privatekey ) || { log_error "Cannot write /etc/wireguard/privatekey"; return 1; }
    log_success "Existing WireGuard server taken over: same key, port, address and peers."
    log_info "Copy of the old file: $WG_CONF.before-samnet"
    if grep -qiE '^[[:space:]]*(PreUp|PostUp|PreDown|PostDown|Table|FwMark)[[:space:]]*=' "$WG_CONF.before-samnet"; then
        log_warn "Its own PostUp/PostDown/Table lines are not used any more. SamNet-WG sets up NAT itself."
    fi
}

# ══════════════════════════════════════════════════════════════════════════════
# 6.6 HTTPS/SSL CONFIGURATION
# ══════════════════════════════════════════════════════════════════════════════

# setup_https DOMAIN [EMAIL]: certificate from Let's Encrypt, then the Web UI on 443.
setup_https() {
    local domain="$1" email="${2:-}" mail_opt=(--register-unsafely-without-email) log old_mode old_ui
    if valid_ipv4 "$domain" || ! valid_endpoint_host "$domain"; then
        log_error "'$domain' is not a domain name. HTTPS needs one, like vpn.example.com."
        return 1
    fi
    https_ports_free || return 1
    [[ -n "$email" ]] && mail_opt=(--email "$email")
    if ! command -v certbot &>/dev/null; then
        pkg_install certbot || return 1
        hash -r
    fi
    mkdir -p /var/www/certbot
    # Opens the ports 80 and 443 in our firewall before the check from outside.
    old_mode=$(db_get_config web_ui_mode); old_ui=$(db_get_config web_ui_enabled)
    db_set_config web_ui_mode https && db_set_config web_ui_enabled true && apply_firewall || return 1
    log_info "Requesting a certificate for $domain (port 80 must be reachable from the internet)..."
    log=$(mktemp) || return 1
    # The Web UI uses port 80, so certbot stops it for a moment, also at every renewal.
    if ! certbot certonly --standalone -d "$domain" --non-interactive --agree-tos "${mail_opt[@]}" \
            --cert-name samnet-wg --pre-hook "docker stop samnet-wg-ui || true" \
            --post-hook "docker start samnet-wg-ui || true" </dev/null >"$log" 2>&1; then
        log_error "No certificate for $domain. Certbot says:"
        grep -vE '^[[:space:]]*$|^[- ]+$' "$log" | tail -n 8 | sed 's/^/      /' >&2
        rm -f "${log:?}"
        db_set_config web_ui_mode "${old_mode:-lan}"; db_set_config web_ui_enabled "${old_ui:-false}"
        apply_firewall >/dev/null
        return 1
    fi
    rm -f "${log:?}"
    if ! systemctl enable --now certbot.timer >/dev/null 2>&1 && ! systemctl enable --now certbot-renew.timer >/dev/null 2>&1; then
        echo "17 3 * * * root certbot renew --quiet" > /etc/cron.d/samnet-wg-certbot
    fi
    db_set_config ssl_domain "$domain" && db_set_config ssl_enabled true || { log_error "Settings could not be saved"; return 1; }
    start_ui_container
}

# ══════════════════════════════════════════════════════════════════════════════
# 6.5 SUBNET CONFIGURATION
# ══════════════════════════════════════════════════════════════════════════════

# IP Pool presets - /24 ranges (most common, shown first)
IP_POOL_PRESETS=(
    "pool_a|10.100.0.0/24|254|Pool A (10.100.0.x) - Default, works for most [RECOMMENDED]"
    "pool_b|10.200.0.0/24|254|Pool B (10.200.0.x) - Use if 10.100 conflicts"
    "pool_c|10.50.0.0/24|254|Pool C (10.50.0.x) - Lower range, avoids common VPCs"
    "pool_d|172.30.0.0/24|254|Pool D (172.30.0.x) - Class B Range"
    "pool_e|192.168.100.0/24|254|Pool E (192.168.100.x) - Classic format, familiar"
    "pool_f|10.7.0.0/24|254|Pool F (10.7.0.x) - Custom range"
)

# Size-based presets (larger to smaller, for scaling needs)
SIZE_PRESETS=(
    "small|10.100.0.0/28|14|/28 - Small Office (up to 14 devices)"
    "medium|10.100.0.0/25|126|/25 - Medium Team (up to 126 devices)"
    "enterprise|10.100.0.0/22|1022|/22 - Enterprise (up to 1,022 devices)"
    "large_ent|10.100.0.0/21|2046|/21 - Large Enterprise (up to 2,046 devices)"
    "carrier|10.100.0.0/20|4094|/20 - Carrier (up to 4,094 devices)"
    "huge|10.100.0.0/19|8190|/19 - Huge (up to 8,190 devices)"
    "massive|10.100.0.0/18|16382|/18 - Massive (up to 16,382 devices)"
    "colossal|10.100.0.0/17|32766|/17 - Colossal (up to 32,766 devices)"
)

# Start wg0, or bring a running wg0 in line with wg0.conf.
ensure_wg_up() {
    local want live mtu
    systemctl enable wg-quick@wg0 >/dev/null 2>&1
    if wg_is_up; then
        want=$(conf_get "$WG_CONF" Address)
        live=$(ip -4 -o addr show dev wg0 | awk '{print $4; exit}')
        if [[ "$want" == "$live" ]]; then
            mtu=$(conf_get "$WG_CONF" MTU)
            [[ -n "$mtu" ]] && ip link set dev wg0 mtu "$mtu" 2>/dev/null
            if ! wg_apply; then log_error "$PEER_ERR"; return 1; fi
            log_success "WireGuard is running with the current settings"
            return 0
        fi
        log_info "Server address changes from $live to $want, restarting WireGuard..."
        usage_collect
        if systemctl is-active --quiet wg-quick@wg0; then systemctl stop wg-quick@wg0; else wg-quick down wg0 >/dev/null 2>&1; fi
        wg_is_up && ip link del wg0 2>/dev/null
    else
        log_info "Starting WireGuard..."
    fi
    if ! systemctl restart wg-quick@wg0 || ! wg_is_up; then
        log_error "WireGuard did not start. Last log lines:"
        journalctl -n 15 -u wg-quick@wg0 --no-pager -o cat 2>/dev/null | sed -E 's#[A-Za-z0-9+/]{42,}=?#(key hidden)#g; s/^/      /' >&2
        want=$(conf_get "$WG_CONF" ListenPort)
        if ss -Hlnup "sport = :$want" 2>/dev/null | grep -q .; then
            log_error "UDP port $want is already used: $(ss -Hlnup "sport = :$want" | awk '{print $NF; exit}')"
        fi
        return 1
    fi
    log_success "WireGuard is running"
}

# ══════════════════════════════════════════════════════════════════════════════
# 6.7 FIREWALL
# ══════════════════════════════════════════════════════════════════════════════
# firewall_mode: samnet   = our table samnet-ports decides which ports are open
#                external = UFW, firewalld or something else decides
#                none     = nothing is filtered
# NAT and forwarding for the VPN are the same in every mode (/etc/samnet/firewall.sh).

readonly FW_PORTS_NAME="samnet-ports.nft"
readonly FW_PORTS_FILE="/etc/$FW_PORTS_NAME"
FW_KEEP_PORTS="yes"   # new ports table: keep ports open that programs listen on now

# Rules on the input hook that only ban addresses or belong to a tool that opens
# its own ports. They work next to our table and are no reason to stay out.
readonly FW_NEUTRAL='f2b-|crowdsec|ts-input|docker|libvirt|kube-|samnet'

# Prints the name of a firewall that already filters incoming traffic.
fw_detect_external() {
    if ufw status 2>/dev/null | grep -q "^Status: active"; then echo ufw; return; fi
    if firewall-cmd --state &>/dev/null; then echo firewalld; return; fi
    if iptables -w 5 -S INPUT 2>/dev/null | grep -viE -- "$FW_NEUTRAL" | grep -qE '^-A INPUT |^-P INPUT (DROP|REJECT)'; then echo iptables; return; fi
    nft list ruleset 2>/dev/null | awk -v skip="$FW_NEUTRAL" '
        /^table / { skip_table = (tolower($0) ~ skip) }
        /^[ \t]*chain / { hook = 0; next }
        /^[ \t]*type .* hook / { hook = (/hook input/ && !skip_table); if (hook && /policy drop/) hit = 1; next }
        /^[ \t]*(\}|#|$)/ { next }
        hook && tolower($0) !~ skip { hit = 1 }
        END { if (hit) print "nftables" }'
}

get_firewall_mode() {
    local mode; mode=$(db_get_config "firewall_mode" 2>/dev/null)
    case "$mode" in samnet|external|none) echo "$mode"; return ;; esac
    if [[ -s "$FW_PORTS_FILE" ]] || nft list table inet samnet-ports &>/dev/null; then echo samnet
    elif [[ -n "$(fw_detect_external)" ]]; then echo external
    else echo samnet; fi
}

# Every port on which this server takes SSH connections. Never prints nothing.
fw_ssh_ports() {
    local bin pid=$$ ports
    ports=$({
        bin=$(command -v sshd || echo /usr/sbin/sshd)
        if [[ -x "$bin" ]]; then
            [[ -d /run/sshd ]] || mkdir -m 755 /run/sshd 2>/dev/null   # "sshd -T" needs it
            "$bin" -T 2>/dev/null | awk '$1 == "port" { print $2 } $1 == "listenaddress" { n = split($2, a, ":"); print a[n] }'
        fi
        cat /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf 2>/dev/null | awk -F'[ \t=]+' '{ sub(/^[ \t]+/, "") } tolower($1) == "port" { print $2 }'
        ss -Htlnp 2>/dev/null | awk '/"(sshd|dropbear)/ { n = split($4, a, ":"); print a[n] }'
        ss -Htnp state established 2>/dev/null | awk '/"(sshd|dropbear)/ { n = split($3, a, ":"); print a[n] }'
        systemctl is-active --quiet ssh.socket 2>/dev/null && systemctl show ssh.socket -p Listen --value 2>/dev/null | awk '{ n = split($1, a, ":"); print a[n] }'
        ss -Htln 'sport = :22' 2>/dev/null | grep -q . && echo 22
        # sudo drops SSH_CONNECTION, the login shell above it still has it.
        while [[ "${pid:-0}" -gt 1 ]]; do
            tr '\0' '\n' 2>/dev/null < "/proc/$pid/environ" | awk '/^SSH_CONNECTION=/ { print $4 }'
            pid=$(awk '/^PPid:/ { print $2 }' "/proc/$pid/status" 2>/dev/null)
        done
    } | grep -xE '[1-9][0-9]{0,4}' | awk '$1 <= 65535' | sort -nu)
    echo "${ports:-22}"
}

get_ui_port() {
    local port; port=$(db_get_config web_ui_port 2>/dev/null)
    if valid_port "$port"; then echo "$port"; else echo 80; fi
}

# Ports the Web UI listens on. HTTPS always needs 80 (certificate, redirect) and 443.
fw_ui_ports() {
    [[ "$(db_get_config web_ui_enabled 2>/dev/null)" == "true" ]] || return 0
    if [[ "$(db_get_config web_ui_mode)" == "https" ]]; then printf '80\n443\n'; else get_ui_port; fi
}

# "PORT PROTO PROGRAM" for programs that other machines can reach now and that
# the base rules do not cover.
fw_listeners() {
    local skip; skip=" $( { fw_ssh_ports; fw_ui_ports; } | sed 's|$|/tcp|' | tr '\n' ' ')$(get_listen_port)/udp "
    { wg show all listen-port 2>/dev/null | sed 's/^/WG /'; ss -Hlntup 2>/dev/null; } | awk -v skip="$skip" '
        $1 == "WG" { wg[$3] = "wireguard-" $2; next }
        {
            proto = $1; addr = $5; n = split(addr, a, ":"); port = a[n]
            sub(/:[^:]*$/, "", addr)
            if (addr ~ /^127\./ || addr == "[::1]" || addr ~ /%lo$/ || addr ~ /^\[::ffff:127\./) next
            prog = ""; if (match($0, /"[^"]+"/)) prog = substr($0, RSTART + 1, RLENGTH - 2)
            if (prog == "" && proto == "udp") prog = wg[port]
            if (prog == "docker-proxy") next     # published ports do not pass the input chain
            if (port !~ /^[0-9]+$/ || index(skip, " " port "/" proto " ")) next
            if (proto == "udp" && port ~ /^(68|546|5353|5355)$/) next     # base rules, mDNS
            # High UDP ports are mostly sockets of clients (DNS, NTP). VPN programs use them too.
            if (proto == "udp" && port >= 32768 && prog != "" && prog !~ /^(wireguard|tailscaled|netbird|zerotier|openvpn|mosh)/) next
            if (!seen[port proto]++) print port, proto, (prog == "" ? "unknown" : prog)
        }' | sort -n
}

# The user's own rules, one per line, from the live table or else the saved file.
fw_user_rules() {
    { nft list chain inet samnet-ports input 2>/dev/null || cat "$FW_PORTS_FILE" 2>/dev/null; } | awk '
        { gsub(/^[ \t]+|[ \t;]+$/, "") }
        part != "" { $0 = part " " $0; part = "" }
        !/^(table|chain|delete)/ && /\{/ && !/\}/ { part = $0; next }      # a long set goes over several lines
        /^(table|chain|delete|type|\}|#|$)/ { next }
        /comment "(allow-loopback|allow-return-traffic|vpn-clients|docker-bridge|docker-custom-networks|icmp|icmpv6|dhcp-client|dhcpv6-client|wireguard-vpn|sshd-port|web-ui|tailscale)"$/ { next }
        /^(ip protocol icmp|ip6 nexthdr (ipv6-icmp|icmpv6)) accept$/ { next }
        /^tcp dport 22 accept comment "ssh"$/ { next }                      # old versions always added it
        !seen[$0]++'
}

# The complete ports table. The user's rules come on stdin. This is the only place
# that writes it, so that no preset or wizard can forget a rule the server needs.
fw_ports_ruleset() {
    local rules port; rules=$(cat)
    cat <<NFT
table inet samnet-ports {}
delete table inet samnet-ports
table inet samnet-ports {
    chain input {
        type filter hook input priority -10; policy drop;
        iifname "lo" accept comment "allow-loopback"
        ct state established,related accept comment "allow-return-traffic"
$(grep -E '(^|[[:space:]])(drop|reject)([[:space:]]|$)' <<< "$rules")
        iifname "wg0" accept comment "vpn-clients"
        iifname "tailscale0" accept comment "tailscale"
        iifname "docker0" accept comment "docker-bridge"
        iifname "br-*" accept comment "docker-custom-networks"
        meta l4proto icmp accept comment "icmp"
        meta l4proto ipv6-icmp accept comment "icmpv6"
        udp sport 67 udp dport 68 accept comment "dhcp-client"
        udp dport 546 accept comment "dhcpv6-client"
        udp dport $(get_listen_port) accept comment "wireguard-vpn"
$(fw_ssh_ports | sed 's/.*/        tcp dport & accept comment "sshd-port"/')
$(fw_ui_ports | sed 's/.*/        tcp dport & accept comment "web-ui"/')
$(grep -vE '(^|[[:space:]])(drop|reject)([[:space:]]|$)' <<< "$rules")
    }
}
NFT
}

# Save and load the ports table. The user's rules come on stdin. The old table
# stays in place when nft does not accept the new one.
fw_ports_commit() {
    local tmp err; tmp=$(mktemp /etc/.samnet-ports.XXXXXX) || { log_error "Cannot write to /etc"; return 1; }
    chmod 600 "$tmp"
    fw_ports_ruleset | grep -v '^[[:space:]]*$' > "$tmp"
    if ! err=$(nft -f "$tmp" 2>&1); then
        rm -f "${tmp:?}"
        log_error "nft refused the port rules, nothing was changed: $(grep -m1 Error <<< "$err")"
        return 1
    fi
    mv -f "$tmp" "$FW_PORTS_FILE" || { rm -f "${tmp:?}"; log_error "Cannot save $FW_PORTS_FILE. The rules are lost at the next restart."; return 1; }
}

# Used by wg-quick (PostUp/PostDown), our systemd units and apply_firewall.
write_fw_script() {
    local tmp mode; mode=$(get_firewall_mode)
    mkdir -p /etc/samnet && tmp=$(mktemp /etc/samnet/.fw.XXXXXX) || { log_error "Cannot write to /etc/samnet"; return 1; }
    {
        printf '#!/bin/bash\n# Generated by samnet.sh v%s, changes are lost.\nMODE="%s"\n' "$SAMNET_VERSION" "$mode"
        cat <<'FW'
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
NAT=/etc/samnet/samnet.nft
PORTS=/etc/samnet-ports.nft
rc=0
fail() { echo "samnet firewall: $1" >&2; rc=1; }
ipt() { iptables -w 10 "$@" -m comment --comment samnet-wg -j ACCEPT 2>/dev/null; }

case "${1:-}" in
up)
    [ "$(cat /proc/sys/net/ipv4/ip_forward)" = 1 ] || echo 1 2>/dev/null > /proc/sys/net/ipv4/ip_forward || fail "cannot turn on IPv4 forwarding"
    net=$(awk -F= 'tolower($1) ~ /^[ \t]*address[ \t]*$/ { split($2, a, ","); gsub(/[ \t\r]/, "", a[1]); print a[1]; exit }' /etc/wireguard/wg0.conf)
    # The first rule needs kernel 5.7, the second one also works before that.
    cat > "$NAT.new" <<NFT
table ip samnet-nat {}
delete table ip samnet-nat
table ip samnet-nat {
    chain postrouting {
        type nat hook postrouting priority 100; policy accept;
        iifname "wg0" oifname != "wg0" masquerade
        ip saddr $net oifname != "wg0" masquerade
    }
}
NFT
    if nft -f "$NAT.new"; then mv -f "$NAT.new" "$NAT"; else fail "NAT rules were refused, VPN clients have no internet"; fi
    if [ "$MODE" = samnet ] && [ -s "$PORTS" ]; then nft -f "$PORTS" || fail "$PORTS was refused"; fi
    # Docker, UFW and others drop forwarded packets in iptables, so the VPN is allowed there.
    if command -v iptables >/dev/null 2>&1; then
        ipt -C FORWARD -i wg0 || ipt -I FORWARD -i wg0 || fail "iptables refused the rule for traffic from wg0"
        ipt -C FORWARD -o wg0 -m conntrack --ctstate ESTABLISHED,RELATED ||
            ipt -I FORWARD -o wg0 -m conntrack --ctstate ESTABLISHED,RELATED || fail "iptables refused the rule for traffic to wg0"
    fi
    ;;
down)
    # The ports table stays: it protects the server, not only the VPN.
    nft delete table ip samnet-nat 2>/dev/null
    while ipt -D FORWARD -i wg0; do :; done
    while ipt -D FORWARD -o wg0 -m conntrack --ctstate ESTABLISHED,RELATED; do :; done
    ;;
sync)
    # The API could not change wg0 itself, or changed the subnet. First remove the
    # trigger, so that a change during this run starts another one.
    rm -f /etc/wireguard/.reload_trigger
    exec 9>>/etc/wireguard/.samnet.lock && flock -w 30 9 || { echo "samnet: another operation is still running" >&2; exit 1; }
    wg show wg0 >/dev/null 2>&1 || exit 0
    wg syncconf wg0 <(wg-quick strip wg0) || fail "wg0.conf was refused"
    exec 9>&-
    "$0" up || rc=1
    ;;
*) echo "Usage: $0 up|down|sync"; exit 2 ;;
esac
exit $rc
FW
    } > "$tmp" && chmod 700 "$tmp" && mv -f "$tmp" "$FW_UP_SCRIPT" || { rm -f "${tmp:?}"; log_error "Cannot write $FW_UP_SCRIPT"; return 1; }
    # SELinux: wg-quick may only start programs with this label.
    if command -v chcon &>/dev/null && selinuxenabled 2>/dev/null; then chcon -t bin_t "$FW_UP_SCRIPT" 2>/dev/null; fi
    return 0
}

# Things v1.0.4 and older left behind.
fw_remove_legacy() {
    local line conf=/etc/nftables.conf
    nft delete table inet samnet-filter 2>/dev/null
    nft delete table ip6 samnet-nat6 2>/dev/null
    if iptables -w 5 -S FORWARD 2>/dev/null | grep -q -- '--comment "\?samnet-wg.*-m state\|-m state.*samnet-wg'; then
        iptables -w 5 -S FORWARD | grep samnet-wg | while read -r line; do
            # shellcheck disable=SC2086
            iptables -w 5 -D ${line#-A } 2>/dev/null
        done
    fi
    iptables -w 5 -t nat -S POSTROUTING 2>/dev/null | grep samnet-wg | while read -r line; do
        # shellcheck disable=SC2086
        iptables -w 5 -t nat -D ${line#-A } 2>/dev/null
    done
    [[ -f /etc/iptables/rules.v4 ]] && sed -i '/^-A .*samnet-wg/d' /etc/iptables/rules.v4
    if grep -qsF 'include "/etc/samnet/samnet.nft"' "$conf"; then
        cp -p "$conf" "$conf.samnet.bak"
        sed -i -e '\|^include "/etc/samnet/samnet.nft"|d' -e '/^# SamNet-WG VPN rules/d' "$conf"
        # Old versions also turned nftables.service on. Its stock file only empties
        # all rules (UFW, Docker), so turn it off again unless it holds real rules.
        if ! sed 's/#.*//' "$conf" | grep -vE '^[[:space:]]*(flush ruleset|table .*|chain .*|type .*|\}|)[[:space:]]*$' | grep -q .; then
            systemctl disable nftables >/dev/null 2>&1
        fi
    fi
    if [[ -f /etc/docker/daemon.json.bak && "$(tr -d ' \n' < /etc/docker/daemon.json 2>/dev/null)" == '{"dns":["8.8.8.8","1.1.1.1"]}' ]]; then
        log_warn "An older SamNet version replaced /etc/docker/daemon.json. Your own file is /etc/docker/daemon.json.bak; copy it back and restart Docker."
    fi
    return 0
}

# Open the VPN port in the firewall that the user runs.
fw_open_external() {
    local port fw ui; port=$(get_listen_port); fw=$(fw_detect_external)
    case "$fw" in
        ufw)
            if ufw allow "$port/udp" comment 'samnet-wg' >/dev/null 2>&1; then log_success "UFW: opened $port/udp for the VPN"
            else log_warn "UFW did not accept the rule. Run: ufw allow $port/udp"; fi
            log_info "To let VPN clients reach services on this server: ufw allow in on wg0"
            for ui in $(fw_ui_ports); do log_info "To reach the Web UI from outside the VPN: ufw allow $ui/tcp"; done
            ;;
        firewalld)
            if firewall-cmd -q --permanent --add-port="$port/udp" && firewall-cmd -q --add-port="$port/udp" &&
               firewall-cmd -q --permanent --zone=trusted --change-interface=wg0 && firewall-cmd -q --zone=trusted --change-interface=wg0; then
                log_success "firewalld: opened $port/udp and put wg0 in the zone 'trusted'"
            else
                log_warn "firewalld did not accept the rules. Open UDP port $port and put wg0 in the zone 'trusted' by hand."
            fi
            for ui in $(fw_ui_ports); do log_info "To reach the Web UI from outside the VPN: firewall-cmd --permanent --add-port=$ui/tcp; firewall-cmd --reload"; done
            ;;
        *) log_info "Open UDP port $port in your own firewall${fw:+ ($fw)}, or clients cannot connect." ;;
    esac
}

# Bring every firewall rule in line with the settings. Never asks anything and
# never closes a port that a user opened.
apply_firewall() {
    local mode rules port proto prog
    if ! command -v nft &>/dev/null; then log_error "nftables is not installed (command 'nft')."; return 1; fi
    if [[ ! -f "$WG_CONF" ]]; then log_error "$WG_CONF does not exist yet. Run the install first."; return 1; fi
    mode=$(get_firewall_mode)
    write_fw_script || return 1
    fw_remove_legacy
    printf '# VPN clients reach the internet through this server\nnet.ipv4.ip_forward = 1\n' > /etc/sysctl.d/99-samnet.conf

    if [[ "$mode" == "samnet" ]]; then
        rules=$(fw_user_rules)
        if [[ ! -s "$FW_PORTS_FILE" && "$FW_KEEP_PORTS" == "yes" ]] && ! nft list table inet samnet-ports &>/dev/null; then
            while read -r port proto prog; do
                [[ -n "$port" ]] || continue
                rules+="$proto dport $port accept comment \"${prog//[^A-Za-z0-9._-]/}\""$'\n'
                log_info "Port $port/$proto stays open ($prog uses it)"
            done < <(fw_listeners)
        fi
        fw_ports_commit <<< "$rules" || return 1
    else
        nft delete table inet samnet-ports 2>/dev/null
        rm -f "$FW_PORTS_FILE"
    fi
    if ! "$FW_UP_SCRIPT" up; then
        log_error "Not all VPN rules could be loaded (see the lines above)."
        return 1
    fi
    [[ "$mode" == "external" ]] && fw_open_external
    if [[ "$mode" == "samnet" ]]; then
        [[ -z "$(fw_detect_external)" ]] || log_warn "Another firewall ($(fw_detect_external)) filters too. A port must be open in both."
        log_success "Firewall active. SSH: $(fw_ssh_ports | tr '\n' ' ')VPN: $(get_listen_port)/udp"
    else
        log_success "VPN routing active (firewall mode: $mode)"
    fi
    return 0
}

fw_require_samnet_mode() {
    local mode; mode=$(get_firewall_mode)
    if [[ "$mode" != "samnet" ]]; then
        log_error "Ports are not managed here (firewall mode: $mode). Use your own firewall tool, or change the mode."
        return 1
    fi
}

# add_firewall_port PORT [tcp|udp] [LABEL]
add_firewall_port() {
    local port="$1" proto="${2:-tcp}" label rules
    if ! valid_port "$port"; then log_error "Invalid port number: $port (1-65535)"; return 1; fi
    if [[ "$proto" != "tcp" && "$proto" != "udp" ]]; then log_error "Invalid protocol: $proto (tcp or udp)"; return 1; fi
    fw_require_samnet_mode || return 1
    if fw_port_line "$port" "$proto" | grep -q .; then log_warn "Port $port/$proto is already open"; return 0; fi
    label="${3:-user-defined}"; label="${label#user: }"; label="${label//[^A-Za-z0-9 ._:-]/}"; label="${label:0:40}"
    rules=$(fw_user_rules)
    # "user:" keeps the label apart from the names of the fixed rules.
    fw_ports_commit <<< "$rules"$'\n'"$proto dport $port accept comment \"user: ${label:-user-defined}\"" || return 1
    log_success "Opened port $port/$proto (${label:-user-defined})"
}

# The live rules that open exactly this port to everybody.
fw_port_line() { nft list chain inet samnet-ports input 2>/dev/null | grep -E "^[[:space:]]*$2 dport $1 accept( |\$)"; }

remove_firewall_port() {
    local port="$1" proto="${2:-tcp}" rules other
    if ! valid_port "$port"; then log_error "Invalid port number: $port (1-65535)"; return 1; fi
    if [[ "$proto" != "tcp" && "$proto" != "udp" ]]; then log_error "Invalid protocol: $proto (tcp or udp)"; return 1; fi
    fw_require_samnet_mode || return 1
    case "$(fw_port_line "$port" "$proto")" in
        *'"wireguard-vpn"'*) log_error "$port/$proto is the VPN port. Without it no client can connect."; return 1 ;;
        *'"sshd-port"'*) log_error "SSH listens on $port/$proto. It stays open so that you cannot lock yourself out."; return 1 ;;
        *'"web-ui"'*) log_error "The Web UI uses $port/$proto. Turn off the Web UI to close it."; return 1 ;;
    esac
    rules=$(fw_user_rules)
    fw_ports_commit <<< "$(grep -vE "^$proto dport $port accept( |\$)" <<< "$rules")" || return 1
    if [[ -n "$(fw_port_line "$port" "$proto")" ]]; then log_error "Port $port/$proto is still open."; return 1; fi
    other=$(fw_user_rules | grep accept | grep -E "^(${proto} |.* ${proto} )dport" | sed 's/ comment ".*//' | grep -E "[^0-9]$port([^0-9]|\$)" | head -n 1)
    if [[ -n "$other" ]]; then log_warn "One of your own rules still mentions $port: $other"; return 1; fi
    if [[ "$rules" == "$(fw_user_rules)" ]]; then log_warn "Port $port/$proto was not open"; return 1; fi
    log_success "Closed port $port/$proto"
}

# ══════════════════════════════════════════════════════════════════════════════
# 7. INSTALLATION ENGINE
# ══════════════════════════════════════════════════════════════════════════════

# True when another program than our wg0 uses a UDP port.
vpn_port_busy() {
    [[ "$(wg show wg0 listen-port 2>/dev/null)" == "$1" ]] && return 1
    ss -Hlun "sport = :$1" 2>/dev/null | grep -q .
}

# Name of the program on a UDP port. Kernel WireGuard shows no program.
udp_port_holder() {
    local iface
    iface=$(wg show all listen-port 2>/dev/null | awk -v p="$1" '$2 == p { print $1; exit }')
    if [[ -n "$iface" ]]; then echo "the WireGuard interface $iface"; return; fi
    ss -Hlunp "sport = :$1" 2>/dev/null | sed -n '1s/.*users:(("\([^"]*\)".*/\1/p' | grep . || echo "another program"
}

# subnet_conflict CIDR: prints the network of this server that overlaps with it.
subnet_conflict() {
    local net start size other dev bits o_start o_size
    net=$(subnet_network "$1") || return 0
    start=$(ip2int "${net%/*}"); size=$((1 << (32 - ${net#*/})))
    while read -r other dev; do
        [[ "$dev" != "wg0" && "$other" =~ ^[0-9.]+(/[0-9]+)?$ ]] || continue
        bits="${other#*/}"; [[ "$other" == */* ]] || bits=32
        o_start=$(ip2int "${other%/*}"); o_size=$((1 << (32 - bits)))
        if (( start < o_start + o_size && o_start < start + size )); then echo "$other ($dev)"; return 0; fi
    done < <(ip -4 route show table all type unicast 2>/dev/null | awk '$1 != "default" { for (i = 2; i < NF; i++) if ($i == "dev") print $1, $(i + 1) }')
}

# Checks that change nothing. A failure here means: nothing was touched.
run_preflight_checks() {
    log_info "Checking this server..."
    if [[ ! -d /run/systemd/system ]]; then
        log_error "This system does not run systemd. SamNet-WG needs it to start WireGuard."
        return 1
    fi
    if [[ -z "$(os_family)" ]]; then
        log_error "This Linux distribution is not supported. SamNet-WG needs a Debian, Ubuntu, RHEL, Rocky, Alma, CentOS or Fedora system."
        return 1
    fi
    modprobe wireguard 2>/dev/null
    if ! wg_is_up; then
        if ip link show wg0 &>/dev/null && [[ ! -f "$WG_CONF" ]]; then
            log_error "Another program already uses the interface name wg0, and there is no $WG_CONF. Remove or rename that interface first."
            return 1
        fi
        ip link del samnet-test 2>/dev/null
        if ! ip link add samnet-test type wireguard 2>/dev/null; then
            log_error "This kernel ($(uname -r)) has no WireGuard support. Update the kernel. On OpenVZ or LXC servers, ask your provider."
            return 1
        fi
        ip link del samnet-test
    fi
    if wg_is_up && [[ ! -f "$WG_CONF" ]]; then
        log_error "wg0 is running, but there is no $WG_CONF. Another program made it (for example Docker or NetworkManager). Stop it there first."
        return 1
    fi
    check_handmade_conf || return 1
    if (( $(df -Pk /var 2>/dev/null | awk 'NR == 2 { print $4 }') < 2000000 )); then
        log_warn "Less than 2 GB free on /var. The API and Web UI may not fit."
    fi
    log_success "This server can run SamNet-WG"
}

is_public_ipv4() {
    valid_ipv4 "$1" && [[ ! "$1" =~ ^(0|10|127|22[4-9]|23[0-9]|24[0-9]|25[0-5])\.|^192\.168\.|^169\.254\.|^172\.(1[6-9]|2[0-9]|3[01])\.|^100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\. ]]
}

# Prints the public IPv4 address. When it cannot be found, prints the LAN address
# (if any) and returns 1, so callers can show it but should not save it.
detect_public_ip() {
    local ip url
    for url in https://api.ipify.org https://icanhazip.com https://ifconfig.me/ip; do
        ip=$(curl -4 -fsS --connect-timeout 2 --max-time 5 "$url" 2>/dev/null | tr -d '[:space:]')
        if is_public_ipv4 "$ip"; then echo "$ip"; return 0; fi
    done
    ip=$(ip -4 route get 8.8.8.8 2>/dev/null | grep -oP 'src \K[0-9.]+' | head -1)
    [[ -n "$ip" ]] && echo "$ip"
    is_public_ipv4 "$ip"
}

# ─── System integration ───────────────────────────────────────────────────────

# Units and jobs that belong to this version. Safe to run at any time, asks
# nothing. Also brings installations of older versions up to date.
ensure_system_integration() {
    [[ -f "$WG_CONF" ]] && wg_conf_is_ours || return 0
    local rc=0 old
    old=$(cat "$FW_UP_SCRIPT" 2>/dev/null)
    write_fw_script || return 1
    if ! grep -qF "PostUp = $FW_UP_SCRIPT up" "$WG_CONF"; then
        write_wg_conf || { log_error "wg0.conf could not be updated: $PEER_ERR"; rc=1; }
    fi
    if [[ "$old" != "$(cat "$FW_UP_SCRIPT")" ]]; then apply_firewall || rc=1; fi

    # Old versions ran this one as an endless loop.
    systemctl disable --now samnet-wg-sync.service >/dev/null 2>&1
    cat > /etc/systemd/system/samnet-wg-sync.service <<UNIT
[Unit]
Description=SamNet-WG: apply changes that the API could not apply itself
StartLimitIntervalSec=0

[Service]
Type=oneshot
ExecStart=/bin/bash $FW_UP_SCRIPT sync
UNIT
    cat > /etc/systemd/system/samnet-wg-sync.path <<'UNIT'
[Unit]
Description=SamNet-WG: wait for changes made by the API

[Path]
PathExists=/etc/wireguard/.reload_trigger
TriggerLimitIntervalSec=0

[Install]
WantedBy=multi-user.target
UNIT
    # Other firewall services delete our rules when they start, so follow them.
    cat > /etc/systemd/system/samnet-firewall.service <<UNIT
[Unit]
Description=SamNet-WG firewall and NAT rules
After=network-pre.target nftables.service ufw.service firewalld.service docker.service
PartOf=nftables.service ufw.service firewalld.service docker.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/bash $FW_UP_SCRIPT up

[Install]
WantedBy=multi-user.target nftables.service ufw.service firewalld.service docker.service
UNIT
    cat > /etc/cron.d/samnet-wg <<CRON
# SamNet-WG scheduled jobs
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
# Expiry dates and data limits, also when the API does not run
*/5 * * * * root $INSTALL_DIR/samnet.sh --check-expiry >/dev/null 2>&1
# Daily backup. Does nothing while it is turned off.
23 2 * * * root $INSTALL_DIR/samnet.sh backup --scheduled >/dev/null 2>&1
CRON
    chmod 644 /etc/cron.d/samnet-wg
    if [[ ! -d /run/systemd/system ]]; then return $rc; fi
    if ! systemctl daemon-reload || ! systemctl enable samnet-firewall.service >/dev/null 2>&1 ||
       ! systemctl restart samnet-firewall.service || ! systemctl enable --now samnet-wg-sync.path >/dev/null 2>&1; then
        log_error "A SamNet service could not be started. See: systemctl status samnet-firewall samnet-wg-sync.path"
        rc=1
    fi
    systemctl enable --now cron >/dev/null 2>&1 || systemctl enable --now crond >/dev/null 2>&1
    return $rc
}

# ─── Containers ───────────────────────────────────────────────────────────────

# build_image api|ui [docker build options]
build_image() {
    local name="$1" src="$INSTALL_DIR/services/$1" log try; shift
    [[ -f "$src/Dockerfile" ]] || { log_error "$src is missing. Run the installer again."; return 1; }
    log=$(mktemp) || return 1
    for try in 1 2; do
        log_info "Building the $name image (a few minutes)..."
        # Host network: works also where Docker's bridge has no DNS.
        if docker build --network=host --label project=samnet-wg "$@" -t "samnet-wg/$name:latest" "$src" </dev/null >"$log" 2>&1; then
            rm -f "${log:?}"
            return 0
        fi
        [[ $try -eq 2 ]] || { log_warn "The build failed, trying once more..."; sleep 5; }
    done
    log_error "The $name image could not be built. Last lines:"
    tail -n 12 "$log" | sed 's/^/      /' >&2
    rm -f "${log:?}"
    return 1
}

# build_images [docker build options]: API, and the Web UI when it is enabled.
# An image that cannot be built leaves the old one in use.
build_images() {
    local rc=0
    ensure_docker || return 1
    build_image api "$@" || rc=1
    if [[ "$(db_get_config web_ui_enabled)" == "true" ]]; then build_image ui "$@" || rc=1; fi
    docker image prune -f --filter "label=project=samnet-wg" >/dev/null 2>&1
    return $rc
}

# run_container NAME URL [docker run options] IMAGE
# Replaces the container. When the new one does not answer on URL within a
# minute, the old one comes back.
run_container() {
    local name="$1" url="$2" i err; shift 2
    if docker container inspect "$name" &>/dev/null; then
        docker rm -f "$name-old" &>/dev/null
        docker stop "$name" >/dev/null 2>&1
        docker rename "$name" "$name-old" || { log_error "Docker could not replace the container $name"; return 1; }
    fi
    if err=$(docker run -d --name "$name" --network=host --restart=unless-stopped --label project=samnet-wg "$@" 2>&1 >/dev/null); then
        for ((i = 0; i < 60; i++)); do
            if curl -skf -o /dev/null --max-time 3 "$url"; then
                docker rm -f "$name-old" &>/dev/null
                return 0
            fi
            [[ "$(docker inspect -f '{{.State.Restarting}}{{.RestartCount}}' "$name" 2>/dev/null)" =~ ^(true|false)[0-3]$ ]] || break
            sleep 1
        done
        err=$(docker logs --tail 12 "$name" 2>&1)
    fi
    log_error "The container $name does not work:"
    sed 's/^/      /' <<< "${err:-no answer on $url}" >&2
    docker rm -f "$name" &>/dev/null
    if docker container inspect "$name-old" &>/dev/null; then
        docker rename "$name-old" "$name" && docker start "$name" >/dev/null 2>&1 && log_warn "The previous container runs again."
    fi
    return 1
}

# Options that SELinux systems need to read the mounted folders.
selinux_opt() { if [[ "$(getenforce 2>/dev/null)" == "Enforcing" ]]; then echo "--security-opt=label=disable"; fi; }

# port_holder PORT CONTAINER: name of the program that listens on a TCP port,
# nothing when it is free or used by our own container.
port_holder() {
    local line own published
    line=$(ss -Hltnp "sport = :$1" 2>/dev/null)
    own=$(docker inspect -f '{{.State.Pid}}' "$2" 2>/dev/null)
    if [[ "${own:-0}" != "0" && "$line" == *"pid=$own,"* ]]; then return; fi
    # Docker can publish a port without any program listening on it.
    published=$(docker ps --format '{{.Names}} {{.Ports}}' 2>/dev/null | grep -E ":$1->" | awk '{ print $1; exit }')
    if [[ -n "$published" ]]; then echo "container $published"
    elif [[ -n "$line" ]]; then sed -n '1s/.*users:(("\([^"]*\)".*/\1/p' <<< "$line" | grep . || echo "another program"; fi
}

# pick_ui_port PORT: PORT when it is free, or else the first free alternative.
pick_ui_port() {
    local port used; used=" $(fw_ssh_ports | tr '\n' ' ')$(get_api_port) "
    for port in "$1" 8080 8081 8088 8880; do
        if [[ "$used" != *" $port "* && -z "$(port_holder "$port" samnet-wg-ui)" ]]; then echo "$port"; return 0; fi
    done
    return 1
}

# Choose and save the Web UI port. Other web servers are never touched.
settle_ui_port() {
    local want port; want=$(get_ui_port)
    if ! port=$(pick_ui_port "$want"); then
        log_error "Port $want is used by $(port_holder "$want" samnet-wg-ui), and 8080, 8081, 8088 and 8880 are not free either. Set web_ui_port to a free port."
        return 1
    fi
    if [[ "$port" != "$want" ]]; then log_warn "Port $want is used by $(port_holder "$want" samnet-wg-ui). The Web UI uses port $port."; fi
    db_set_config web_ui_port "$port"
}

# HTTPS needs both ports. Says who holds them.
https_ports_free() {
    local port holder rc=0
    for port in 80 443; do
        holder=$(port_holder "$port" samnet-wg-ui)
        [[ -z "$holder" ]] || { log_error "HTTPS needs port $port, but $holder uses it."; rc=1; }
    done
    return $rc
}

get_ui_url() {
    local port ip
    if [[ "$(db_get_config web_ui_mode)" == "https" ]]; then echo "https://$(db_get_config ssl_domain)"; return; fi
    port=$(get_ui_port)
    ip=$(ip -4 route get 1.1.1.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p')
    [[ -n "$ip" ]] || ip=$(subnet_server_ip "$(get_subnet_cidr)")
    if [[ "$port" == "80" ]]; then echo "http://$ip"; else echo "http://$ip:$port"; fi
}

start_api_container() {
    local port listen host
    port=$(get_api_port)
    if [[ -n "$(port_holder "$port" samnet-wg-api)" ]]; then
        local old="$port"
        port=$(find_available_port $((old + 1))) || { log_error "No free port for the API near $old"; return 1; }
        log_warn "Port $old is used by $(port_holder "$old" samnet-wg-api). The API uses port $port."
    fi
    db_set_config api_port "$port" || { log_error "Settings could not be saved"; return 1; }
    listen=$(db_get_config api_listen); listen="${listen:-127.0.0.1}"
    host="$listen"; [[ "$host" != "0.0.0.0" ]] || host=127.0.0.1
    mkdir -p /var/lib/samnet-wg "$CLIENT_DIR" && chmod 700 /var/lib/samnet-wg "$CLIENT_DIR"
    # shellcheck disable=SC2046
    run_container samnet-wg-api "http://$host:$port/health/live" --cap-add=NET_ADMIN $(selinux_opt) \
        -v /var/lib/samnet-wg:/var/lib/samnet-wg -v /etc/wireguard:/etc/wireguard -v "$CLIENT_DIR:/opt/samnet/clients" \
        -e SAMNET_DB_PATH="$DB_PATH" -e LISTEN_ADDR="$listen" -e PORT="$port" -e INSECURE_HTTP=true -e GIN_MODE=release \
        samnet-wg/api:latest || return 1
    log_success "API is running"
}

start_ui_container() {
    local mode url before; mode=$(db_get_config web_ui_mode)
    if [[ "$mode" == "https" ]]; then
        if [[ ! -s /etc/letsencrypt/live/samnet-wg/fullchain.pem ]]; then
            log_error "There is no certificate yet. Set up HTTPS first (Advanced Tools > Web UI Settings)."
            return 1
        fi
        https_ports_free || return 1
        url="https://127.0.0.1/"
    else
        mode=lan; before=$(get_ui_port)
        settle_ui_port || return 1
        url="http://127.0.0.1:$(get_ui_port)/"
    fi
    mkdir -p /etc/letsencrypt /var/www/certbot
    # shellcheck disable=SC2046
    run_container samnet-wg-ui "$url" $(selinux_opt) \
        -v /etc/letsencrypt:/etc/letsencrypt:ro -v /var/www/certbot:/var/www/certbot:ro \
        -e NGINX_MODE="$mode" -e API_PORT="$(get_api_port)" -e UI_PORT="$(get_ui_port)" \
        samnet-wg/ui:latest || return 1
    if [[ "$mode" == "lan" && "$before" != "$(get_ui_port)" ]]; then apply_firewall >/dev/null; fi
    log_success "Web UI is running: $(get_ui_url)"
}

# ─── Install settings ─────────────────────────────────────────────────────────
# The W_* variables hold the choices. Nothing is saved before "Apply".

# Fill them: saved settings win, then an existing wg0.conf, then defaults.
load_install_settings() {
    local preset cidr port
    W_FRESH=no; [[ -f "$WG_CONF" ]] || W_FRESH=yes
    W_WAN=$(db_get_config wan_ip 2>/dev/null); W_GUESS="$W_WAN"
    # Without internet this finds only the LAN address. That is a guess for the user to check.
    if [[ -z "$W_WAN" ]] && W_GUESS=$(detect_public_ip); then W_WAN="$W_GUESS"; fi
    W_HOST=$(db_get_config endpoint_hostname 2>/dev/null)
    W_PORT=$(db_get_config listen_port 2>/dev/null)
    W_SUBNET=$(db_get_config subnet_cidr 2>/dev/null)
    W_MTU=$(db_get_config mtu 2>/dev/null)
    if [[ -f "$WG_CONF" ]] && ! wg_conf_is_ours; then
        W_PORT=$(conf_get "$WG_CONF" ListenPort); [[ -n "$W_PORT" ]] || W_PORT=$(wg show wg0 listen-port 2>/dev/null)
        W_SUBNET=$(subnet_network "$(conf_get "$WG_CONF" Address)")
        W_MTU=$(conf_get "$WG_CONF" MTU)
    fi
    valid_port "$W_PORT" || W_PORT=$(conf_get "$WG_CONF" ListenPort)
    valid_port "$W_PORT" || W_PORT=51820
    valid_cidr "$W_SUBNET" || W_SUBNET=$(subnet_network "$(conf_get "$WG_CONF" Address)")
    if [[ "$W_FRESH" == "yes" ]]; then
        if vpn_port_busy "$W_PORT"; then
            for ((port = 51821; port < 51900; port++)); do vpn_port_busy "$port" || break; done
            log_warn "UDP port $W_PORT is used by $(udp_port_holder "$W_PORT"). The VPN uses port $port."
            W_PORT=$port
        fi
        if [[ -z "$W_SUBNET" || -n "$(subnet_conflict "$W_SUBNET")" ]]; then
            W_SUBNET=""
            for preset in "${IP_POOL_PRESETS[@]}"; do
                IFS='|' read -r _ cidr _ <<< "$preset"
                [[ -z "$(subnet_conflict "$cidr")" ]] && { W_SUBNET="$cidr"; break; }
            done
        fi
    fi
    W_UI=$(db_get_config web_ui_enabled 2>/dev/null); W_UI="${W_UI:-false}"
    W_UI_PORT=$(get_ui_port)
    W_FW=$(get_firewall_mode)
    W_KEEP=yes
}

save_install_settings() {
    local pair rc=0
    for pair in "wan_ip=$W_WAN" "endpoint_hostname=$W_HOST" "listen_port=$W_PORT" "subnet_cidr=$W_SUBNET" "mtu=$W_MTU" \
                "firewall_mode=$W_FW" "web_ui_enabled=$W_UI" "web_ui_port=$W_UI_PORT"; do
        [[ -z "${pair#*=}" && "${pair%%=*}" != "endpoint_hostname" ]] || db_set_config "${pair%%=*}" "${pair#*=}" || rc=1
    done
    [[ -n "$(db_get_config web_ui_mode)" ]] || db_set_config web_ui_mode lan || rc=1
    [[ $rc -eq 0 ]] || log_error "The settings could not be saved in $DB_PATH"
    return $rc
}

# Put the API and Web UI sources in place. Old files must not stay in the build folder.
copy_services() {
    [[ "$(realpath "$DIR")" != "$(realpath "$INSTALL_DIR")" ]] || return 0
    if [[ ! -d "$DIR/services" ]]; then
        [[ -d "$INSTALL_DIR/services" ]] && return 0
        log_warn "The folder 'services' is not next to this script, so there is no API and Web UI. Use the install command from the README to get them."
        return 1
    fi
    rm -rf "${INSTALL_DIR:?}/services.new" "${INSTALL_DIR:?}/services.old"
    cp -r "$DIR/services" "$INSTALL_DIR/services.new" || { log_warn "Could not copy the API and Web UI files to $INSTALL_DIR"; return 1; }
    if [[ -d "$INSTALL_DIR/services" ]]; then mv "$INSTALL_DIR/services" "$INSTALL_DIR/services.old"; fi
    mv "$INSTALL_DIR/services.new" "$INSTALL_DIR/services"
    rm -rf "${INSTALL_DIR:?}/services.old"
}

# API, Web UI and login. A failure here leaves the VPN running.
deploy_containers() {
    local rc=0 ui; ui=$(db_get_config web_ui_enabled)
    copy_services && ensure_docker || return 1
    build_images || rc=1
    # Docker changes the FORWARD chain when it starts.
    "$FW_UP_SCRIPT" up || rc=1
    docker image inspect samnet-wg/api:latest &>/dev/null || return 1
    if start_api_container; then
        if [[ "$(db_query "SELECT COUNT(*) FROM users;")" == "0" ]]; then reset_admin_password save || rc=1; fi
    else rc=1; fi
    if [[ "$ui" == "true" ]]; then
        docker image inspect samnet-wg/ui:latest &>/dev/null && start_ui_container || rc=1
    fi
    return $rc
}

# Installs, or repairs what is there. Fails only when the VPN does not work.
do_install() {
    check_root
    local rc
    exec 8>/run/samnet-install.lock || { log_error "Cannot write to /run"; return 1; }
    if ! flock -n 8; then
        exec 8>&-
        log_error "Another SamNet-WG installation is running."
        return 1
    fi
    _do_install 8>&-; rc=$?   # programs started from here must not keep the lock
    exec 8>&-
    return $rc
}

_do_install() {
    local warn=() INSTALL_SNAP=""
    run_preflight_checks || return 1
    load_install_settings
    if [[ "$INTERACTIVE" == "true" ]]; then
        if ! run_install_wizard; then
            log_info "Installation cancelled. Nothing was changed."
            return 0
        fi
    elif [[ "$W_FRESH" == "no" ]]; then
        log_info "WireGuard is already set up here. Peers and settings stay as they are."
    fi
    if [[ -z "$W_SUBNET" ]]; then
        log_error "All suggested VPN subnets overlap with networks of this server. Use the step-by-step wizard (samnet --interactive)."
        return 1
    fi

    # From here on the VPN. Any failure puts the old state back.
    ensure_dependencies || return 1
    ensure_db_init
    if ! snapshot_install; then log_error "Cannot save the current state in /root"; return 1; fi
    save_install_settings || { rollback_install "settings not saved"; return 1; }
    if [[ "$W_UI" == "true" && "$(db_get_config web_ui_mode)" != "https" ]]; then settle_ui_port || warn+=("The Web UI has no free port."); fi
    adopt_handmade_conf || { rollback_install "the existing wg0.conf could not be taken over"; return 1; }
    gen_server_keys || { rollback_install "no server keys"; return 1; }
    write_wg_conf || { rollback_install "wg0.conf could not be written: $PEER_ERR"; return 1; }
    FW_KEEP_PORTS="$W_KEEP"
    if ! apply_firewall; then FW_KEEP_PORTS=yes; rollback_install "the firewall rules could not be loaded"; return 1; fi
    FW_KEEP_PORTS=yes
    ensure_wg_up || { rollback_install "WireGuard did not start"; return 1; }
    rm -rf "${INSTALL_SNAP:?}"; INSTALL_SNAP=""

    install_self || warn+=("The command 'samnet' could not be installed in /usr/local/bin.")
    rescue_client_files
    ensure_system_integration || warn+=("A system service could not be set up.")
    reconcile_db_with_files || warn+=("The database and the client files could not be compared.")
    deploy_containers || warn+=("The API or Web UI does not run. The VPN works without it; managing peers works with the command 'samnet'. Try again with: samnet --install")

    [[ -n "$W_HOST$W_WAN" ]] || warn+=("The public address of this server could not be found. You are asked for it when you add a peer in the menu.")

    echo
    if [[ ${#warn[@]} -eq 0 ]]; then log_success "SamNet-WG is ready."
    else
        log_success "The VPN is ready, but not everything is:"
        printf '      - %s\n' "${warn[@]}"
    fi
    ui_kv "VPN" "$(get_endpoint_host || echo "public address unknown"):$W_PORT/udp, subnet $W_SUBNET"
    ui_kv "Firewall" "$W_FW mode"
    if [[ "$W_UI" == "true" ]] && docker container inspect samnet-wg-ui &>/dev/null; then ui_kv "Web UI" "$(get_ui_url)"; fi
    ui_kv "Terminal" "sudo samnet"
    if [[ -f "$CRED_FILE" ]]; then ui_kv "Login" "saved in $CRED_FILE"; fi
    if ip -4 route get 1.1.1.1 2>/dev/null | grep -qE ' src (10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.)'; then
        log_warn "This server is behind a router or cloud firewall. Forward UDP port $W_PORT to it there."
    fi
    return 0
}

# Fills the W_* variables. Returns 1 when the user goes back or stops.
# Last step of the install wizard; uses its W_ variables.
draw_install_review() {
    ui_draw_header_mini "Review"
    local ui="no" closed=""
    [[ "$W_UI" != "true" ]] || ui="yes, port $W_UI_PORT"
    ui_box "Nothing was changed so far" \
        "Address:   ${W_HOST:-$W_WAN}" "VPN port:  $W_PORT/udp" "Subnet:    $W_SUBNET" \
        "Web UI:    $ui" "Firewall:  $W_FW mode"
    if [[ "$W_FW" == "samnet" ]]; then
        printf "    SSH stays open: port %s\n" "$(fw_ssh_ports | tr '\n' ' ')"
        if [[ "$W_KEEP" == "no" ]]; then
            closed=$(fw_listeners | awk '{ printf "%s/%s (%s)  ", $1, $2, $3 }')
            [[ -z "$closed" ]] || log_warn "These ports will be closed: $closed"
        fi
    fi
    printf "\n"
    menu_option "A" "Apply" "Install with these settings"
    menu_option "B" "Back" ""
    menu_option "X" "Stop" "Change nothing"
    ui_menu_footer
}

run_install_wizard() {
    local step=1 c last=6 handmade=no
    if [[ "$W_FRESH" == "no" ]]; then
        if wg_conf_is_ours; then
            log_info "SamNet-WG is already installed. A repair keeps all peers, keys and settings."
            ui_confirm "Repair it now?"
            return
        fi
        handmade=yes
        ui_box_info "Existing WireGuard server found" \
            "SamNet-WG can take over $WG_CONF." \
            "Key, port $W_PORT, subnet $W_SUBNET and all peers stay the same." \
            "Its own PostUp/PostDown commands are replaced by ours."
        ui_confirm "Take it over?" || return 1
    fi

    while true; do
        ui_draw_header_mini "Install, step $step of $last"
        case $step in
            1)
                section "Public address"
                printf "  Clients connect to this address. A domain name works too.\n\n"
                c=$(ui_prompt "Address or domain (Q = quit)" "${W_HOST:-$W_GUESS}")
                if [[ "${c^^}" == "Q" ]]; then return 1; fi
                if valid_ipv4 "$c"; then W_WAN="$c"; W_HOST=""; step=2
                elif valid_endpoint_host "$c"; then W_HOST="$c"; step=2
                else log_error "That is not an IPv4 address or domain name."; wait_key; fi
                # The next two steps come from the existing wg0.conf.
                if [[ $step -eq 2 && "$handmade" == "yes" ]]; then step=4; fi
                ;;
            2)
                section "VPN port"
                c=$(ui_prompt "UDP port (B = back)" "$W_PORT")
                if [[ "${c^^}" == "B" ]]; then step=1
                elif ! valid_port "$c"; then log_error "Enter a number from 1 to 65535."; wait_key
                elif vpn_port_busy "$c"; then log_error "UDP port $c is used by $(udp_port_holder "$c")."; wait_key
                else W_PORT="$c"; step=3; fi
                ;;
            3)
                section "VPN subnet"
                run_subnet_wizard
                if [[ -n "$WIZARD_SUBNET" ]]; then W_SUBNET="$WIZARD_SUBNET"; step=4; else step=2; fi
                ;;
            4)
                section "Web UI"
                printf "  Manage the VPN in a web browser. It needs Docker.\n\n"
                menu_option "1" "No Web UI" "Only the terminal"
                menu_option "2" "Web UI" "HTTP, for your local network and the VPN"
                menu_option "B" "Back" ""
                printf "\n"
                c=$(ui_prompt "Select" "$([[ "$W_UI" == "true" ]] && echo 2 || echo 1)")
                case "${c^^}" in
                    1) W_UI=false; step=5 ;;
                    2) wizard_ui_port && { W_UI=true; step=5; } ;;
                    B) if [[ "$handmade" == "yes" ]]; then step=1; else step=3; fi ;;
                esac
                ;;
            5) if run_firewall_mode_wizard install; then step=6; else step=4; fi ;;
            6)
                ui_menu draw_install_review -
                case "${KEY^^}" in
                    A) return 0 ;;
                    B) step=5 ;;
                    X|Q) return 1 ;;
                esac
                ;;
        esac
    done
}

# Ask for the Web UI port. Offers one that no other program uses.
wizard_ui_port() {
    local port holder; port=$(pick_ui_port "$W_UI_PORT") || port=""
    if [[ "$port" != "$W_UI_PORT" ]]; then log_info "Port $W_UI_PORT is used by $(port_holder "$W_UI_PORT" samnet-wg-ui). It keeps running."; fi
    port=$(ui_prompt "Web UI port (B = back)" "$port")
    if [[ "${port^^}" == "B" ]]; then return 1; fi
    if ! valid_port "$port"; then log_error "Enter a number from 1 to 65535."; wait_key; return 1; fi
    holder=$(port_holder "$port" samnet-wg-ui)
    if [[ -z "$holder" && ( "$port" == "$(get_api_port)" || " $(fw_ssh_ports | tr '\n' ' ')" == *" $port "* ) ]]; then holder="SSH or the SamNet API"; fi
    if [[ -n "$holder" ]]; then log_error "Port $port is used by $holder."; wait_key; return 1; fi
    W_UI_PORT="$port"
}

# Sets WIZARD_SUBNET, empty for "back".
run_subnet_wizard() {
    local i=1 cidrs=() cidr desc preset c other
    WIZARD_SUBNET=""
    printf "\n  ${T_BOLD}Recommended:${T_RESET}\n\n"
    for preset in "${IP_POOL_PRESETS[@]}" "" "${SIZE_PRESETS[@]}"; do
        if [[ -z "$preset" ]]; then printf "\n  ${T_BOLD}Other sizes:${T_RESET}\n\n"; continue; fi
        IFS='|' read -r _ cidr _ desc <<< "$preset"
        other=$(subnet_conflict "$cidr")
        [[ -z "$other" ]] || desc="Not possible, overlaps with $other"
        printf "  ${C_CYAN}[%2d]${C_RESET} %-17s ${C_DIM}%s${C_RESET}\n" "$i" "$cidr" "$desc"
        cidrs[i]="$cidr"; i=$((i + 1))
    done
    printf "\n  You can also type your own, like 10.20.30.0/24\n\n"
    while true; do
        c=$(ui_prompt "Number or subnet (B = back)" "$W_SUBNET")
        [[ "${c^^}" == "B" ]] && return 0
        if [[ "$c" =~ ^[0-9]{1,2}$ ]]; then c="${cidrs[$((10#$c))]:-}"; fi
        if ! c=$(subnet_network "$c"); then log_error "Enter a number from the list or a subnet from /16 to /30."; continue; fi
        case "$c" in 10.*|192.168.*|172.1[6-9].*|172.2[0-9].*|172.3[01].*) ;; *) log_error "Use a private subnet (10.x, 172.16-31.x or 192.168.x)."; continue ;; esac
        other=$(subnet_conflict "$c")
        if [[ -n "$other" ]]; then log_error "$c overlaps with $other on this server."; continue; fi
        WIZARD_SUBNET="$c"
        return 0
    done
}

# ══════════════════════════════════════════════════════════════════════════════
# 8. TUI SCREENS
# ══════════════════════════════════════════════════════════════════════════════

draw_install() {
    ui_draw_header_mini "Install & Repair"
    menu_option "1" "Quick Install" "Uses sensible defaults, keeps existing settings"
    menu_option "2" "Step-by-Step Wizard" "You choose address, port, subnet and firewall"
    menu_option "3" "Repair" "Reload config, firewall and services"
    menu_option "4" "Check Only" "Changes nothing"
    printf "\n"
    menu_option "B" "Back" ""
    ui_menu_footer
}

screen_install() {
    while true; do
        ui_menu draw_install
        case "$KEY" in
            1)
                printf "\n"
                if ui_confirm "Install or repair SamNet-WG on this server now?"; then INTERACTIVE=false; do_install; wait_key; fi
                ;;
            2) INTERACTIVE=true; do_install; INTERACTIVE=false; wait_key ;;
            3) run_repair; wait_key ;;
            4) run_dry_validator; wait_key ;;
            b|B|$'\x1b') return ;;
            q|Q) cleanup_exit 0 ;;
        esac
    done
}

draw_advanced() {
    ui_draw_header_mini "Advanced Tools"

    menu_option "1" "Validate" "Check everything, change nothing"
    menu_option "2" "Firewall Diff" "Planned vs applied"
    menu_option "3" "Troubleshooter" "Find problems and fix them"
    menu_option "4" "Repair Wizard" "Rebuild config, firewall and services"
    menu_option "5" "Export Diagnostics" "File for a bug report, without secrets"
    menu_option "6" "Watch Mode" "Live dashboard"
    menu_option "7" "Quick Bench" "Database and API response time"
    menu_option "D" "DDNS Setup" "Configure Dynamic DNS"
    menu_option "W" "Web UI Settings" "Start, stop, HTTPS"
    menu_option "B" "Back" ""
    ui_menu_footer
}

screen_advanced_v2() {
    while true; do
        ui_menu draw_advanced
        case "${KEY^^}" in
            1) run_dry_validator ;;
            2) firewall_diff_viewer ;;
            3) run_troubleshooter ;;
            4) run_repair_wizard ;;
            5) export_diagnostics_bundle ;;
            6) run_watch_mode ;;
            7) quick_bench ;;
            D) configure_ddns ;;
            W) screen_webui_settings ;;
            B|$'\x1b') return ;;
            Q) cleanup_exit 0 ;;
        esac
    done
}

ui_container_running() { docker ps --format '{{.Names}}' 2>/dev/null | grep -qx "samnet-wg-ui"; }

# Start the Web UI, and first whatever it needs. Settings change only on success.
web_ui_enable() {
    local before; before=$(db_get_config web_ui_enabled)
    if ! command -v docker &>/dev/null; then
        log_info "The Web UI needs Docker. Installing it..."
        ( ensure_dependencies true ) || { log_error "Docker could not be installed."; return 1; }
    fi
    # The build, container and firewall functions read these settings.
    [[ -n "$(db_get_config web_ui_mode)" ]] || db_set_config "web_ui_mode" "lan"
    db_set_config "web_ui_enabled" "true" || { log_error "Settings could not be saved."; return 1; }
    # Only what is missing: a full build takes minutes on a small server.
    if ensure_docker &&
       { docker image inspect samnet-wg/api:latest &>/dev/null || build_image api; } &&
       { docker image inspect samnet-wg/ui:latest &>/dev/null || build_image ui; } &&
       start_api_container && start_ui_container && ui_container_running; then
        apply_firewall || log_warn "The firewall could not be updated. The Web UI may be reachable only from this server."
        return 0
    fi
    db_set_config "web_ui_enabled" "${before:-false}"
    return 1
}

web_ui_disable() {
    if ui_container_running && ! docker stop samnet-wg-ui >/dev/null; then return 1; fi
    db_set_config "web_ui_enabled" "false" || return 1
    apply_firewall || log_warn "The firewall could not be updated."
}

# Get a certificate and switch the Web UI to HTTPS.
web_ui_https() {
    local domain email
    domain=$(prompt "Domain that points to this server (e.g. vpn.example.com)")
    [[ -n "$domain" ]] || return 1
    if valid_ipv4 "$domain" || ! valid_endpoint_host "$domain"; then log_error "That is not a valid domain name."; return 1; fi
    email=$(prompt "E-mail for expiry notices" "admin@$domain")
    setup_https "$domain" "$email"
    if [[ "$(db_get_config ssl_domain)" != "$domain" || ! -s /etc/letsencrypt/live/samnet-wg/fullchain.pem ]]; then
        log_error "No certificate was issued. The Web UI stays as it was."
        return 1
    fi
    db_set_config "web_ui_mode" "https"
    web_ui_enable
}

# Uses the variables of screen_webui_settings.
draw_webui_settings() {
    ui_draw_header_mini "Web UI Settings"
    printf "\n    ${C_BOLD}Current Status:${C_RESET}\n"
    if [[ "$running" == "true" ]]; then
        printf "    ├─ Web UI:   ${C_GREEN}Running${C_RESET} at ${C_CYAN}%s${C_RESET}\n" "$(get_ui_url)"
    elif [[ "$enabled" == "true" ]]; then
        printf "    ├─ Web UI:   ${C_RED}Enabled, but not running${C_RESET}\n"
    else
        printf "    ├─ Web UI:   Off\n"
    fi
    printf "    ├─ Mode:     ${C_WHITE}%s${C_RESET}\n" "${mode:-lan}"
    printf "    └─ Domain:   ${C_WHITE}%s${C_RESET}\n\n" "${domain:-not set}"
    
    menu_option "1" "Start Web UI" ""
    menu_option "2" "Stop Web UI" "The background service for limits and DDNS keeps running"
    if [[ "$mode" == "https" ]]; then
        menu_option "3" "Back to HTTP" "Local network only"
    else
        menu_option "3" "Set up HTTPS" "Needs a domain and port 80 from the internet"
    fi
    menu_option "4" "Configure DDNS" "For the WireGuard endpoint"
    menu_option "B" "Back" ""
    ui_menu_footer
}

screen_webui_settings() {
    while true; do
        local enabled=$(db_get_config web_ui_enabled)
        local mode=$(db_get_config web_ui_mode)
        local domain=$(db_get_config ssl_domain)
        local running=false; ui_container_running && running=true
        
        ui_menu draw_webui_settings
        case "${KEY^^}" in
            1)
                if web_ui_enable; then
                    log_success "Web UI is running."
                    [[ "$(db_query "SELECT COUNT(*) FROM users;")" == "0" ]] &&
                        log_warn "There is no login yet. Create one with: samnet --reset-password"
                else
                    log_error "The Web UI did not start. See the messages above."
                fi
                wait_key
                ;;
            2)
                if web_ui_disable; then log_success "Web UI stopped."; else log_error "The Web UI could not be stopped."; fi
                wait_key
                ;;
            3)
                if [[ "$mode" == "https" ]]; then
                    db_set_config "web_ui_mode" "lan"
                    if web_ui_enable; then log_success "The Web UI uses HTTP now."; else log_error "The Web UI did not start."; fi
                elif web_ui_https; then
                    log_success "The Web UI uses HTTPS now."
                elif [[ "$(db_get_config web_ui_mode)" == "https" ]]; then
                    log_error "The Web UI did not start with HTTPS. Going back to HTTP."
                    db_set_config "web_ui_mode" "lan"
                    [[ "$running" != "true" ]] || web_ui_enable
                fi
                wait_key
                ;;
            4) configure_ddns ;;
            B|$'\x1b') return ;;
            Q) cleanup_exit 0 ;;
        esac
    done
}

# ══════════════════════════════════════════════════════════════════════════════
# 9. HELPER OPERATIONS
# ══════════════════════════════════════════════════════════════════════════════

# ok, missing (no file, or empty), unset (peers but no network settings), busy or corrupt
db_health() {
    local out
    [[ -s "$DB_PATH" ]] || { echo "missing"; return; }
    if ! out=$(db_query "PRAGMA quick_check(1);" 2>&1) || [[ "$out" != "ok" ]]; then
        if [[ "$out" == *locked* || "$out" == *busy* ]]; then echo "busy"; else echo "corrupt"; fi
    elif ! out=$(db_query "SELECT CASE WHEN (SELECT COUNT(*) FROM system_config WHERE key IN ('listen_port','subnet_cidr') AND value<>'') = 2 THEN 'ok'
                                  WHEN (SELECT COUNT(*) FROM peers) > 0 THEN 'unset' ELSE 'missing' END FROM (SELECT COUNT(*) FROM peers);" 2>&1); then
        if [[ "$out" == *locked* || "$out" == *busy* ]]; then echo "busy"; else echo "missing"; fi
    else echo "$out"; fi
}

# Used by the validator, the troubleshooter and the repair wizard. Changes nothing.
# Prints one line per check: ok|TEXT  or  bad|TEXT|FIX_FUNCTION|ADVICE
health_checks() {
    local db have want off live
    db=$(db_health)
    case "$db" in
        ok)   echo "ok|Database" ;;
        busy) echo "bad|The database is locked by another program||Wait a minute and try again" ;;
        unset) echo "bad|The database has no network settings||Run the Repair Wizard" ;;
        *)    echo "bad|The database is $db||Restore a backup (Peers > Maintenance) or run the Repair Wizard" ;;
    esac

    if [[ ! -f "$WG_CONF" ]]; then
        echo "bad|WireGuard is not configured||Run Install from the main menu"
        return
    fi
    have=$(awk 'tolower($0) ~ /^[ \t]*publickey[ \t]*=/ { sub(/^[^=]*=[ \t]*/, ""); sub(/[ \t\r]+$/, ""); print }' "$WG_CONF" | sort)
    if [[ -z "$(conf_get "$WG_CONF" PrivateKey)" || -z "$(conf_get "$WG_CONF" ListenPort)" ]] || ! valid_ipv4 "$(conf_ipv4 "$WG_CONF")" ||
       [[ "$(grep -c '^[[:space:]]*\[[Pp]eer\]' "$WG_CONF")" != "$(grep -c . <<< "$have")" ]]; then
        echo "bad|wg0.conf is damaged, WireGuard would not start with it|fix_peers_sync|Run the Repair Wizard"
    else
        echo "ok|WireGuard config"
    fi

    if ! wg_is_up; then
        echo "bad|WireGuard is not running|ensure_wg_up|See: journalctl -u wg-quick@wg0"
    else
        echo "ok|WireGuard interface"
        if [[ "$db" == "ok" ]]; then
            want=$(db_query "SELECT public_key FROM peers WHERE COALESCE(disabled,0)=0;" | sort)
            off=$(db_query "SELECT public_key FROM peers WHERE disabled=1;" | sort)
            live=$(wg show wg0 peers | sort)
            if grep -q . < <(comm -23 <(echo "$want") <(echo "$live"); comm -12 <(echo "$off") <(echo "$live")
                             comm -23 <(echo "$want") <(echo "$have"); comm -12 <(echo "$off") <(echo "$have")); then
                echo "bad|The peers in the database and in WireGuard differ|fix_peers_sync|Run the Repair Wizard"
            else
                echo "ok|Peers are in step"
            fi
        fi
    fi

    if ! nft list table ip samnet-nat &>/dev/null; then
        echo "bad|NAT rules are missing, clients have no internet|apply_firewall|Run the Repair Wizard"
    elif [[ "$(sysctl -n net.ipv4.ip_forward 2>/dev/null)" != "1" ]]; then
        echo "bad|IP forwarding is off, clients have no internet|apply_firewall|Run the Repair Wizard"
    else
        echo "ok|NAT and forwarding"
    fi
    if [[ "$(db_get_config firewall_mode 2>/dev/null)" == "samnet" ]]; then
        if nft list table inet samnet-ports &>/dev/null; then echo "ok|Port filter"
        else echo "bad|The port filter is not loaded, all ports are open|apply_firewall|Run the Repair Wizard"; fi
    fi

    if api_is_deployed; then
        if ! docker info &>/dev/null; then
            echo "bad|Docker is not running|fix_docker|See: journalctl -u docker"
        else
            if curl -sf --max-time 3 "$(get_api_url)/health/live" &>/dev/null; then echo "ok|API"
            else echo "bad|The API does not answer|start_api_container|See: docker logs samnet-wg-api"; fi
            if [[ "$(db_get_config web_ui_enabled 2>/dev/null)" == "true" ]]; then
                if ui_container_running; then echo "ok|Web UI"
                else echo "bad|The Web UI is not running|start_ui_container|See: docker logs samnet-wg-ui"; fi
            fi
        fi
    fi

    if curl -s --max-time 4 -o /dev/null https://github.com 2>/dev/null; then echo "ok|Internet and DNS"
    else echo "bad|No internet access or DNS||Check the network settings of this server"; fi
}

# Servers without Docker, or where the API was never set up, are complete too.
api_is_deployed() {
    command -v docker &>/dev/null || return 1
    [[ "$(db_get_config web_ui_enabled 2>/dev/null)" == "true" ]] || docker ps -a --format '{{.Names}}' 2>/dev/null | grep -qx "samnet-wg-api" ||
        { ! docker info &>/dev/null && [[ -n "$(db_get_config api_port 2>/dev/null)" ]]; }
}

fix_docker() { systemctl start docker && docker info &>/dev/null; }
fix_peers_sync() { PEER_ERR=""; reconcile_db_with_files; write_wg_conf && wg_apply; }

run_dry_validator() {
    ui_draw_header_mini "Validate"
    log_info "Checking. Nothing is changed..."
    printf "\n"
    
    local state text fix advice bad=0
    while IFS='|' read -r state text fix advice; do
        if [[ "$state" == "ok" ]]; then
            log_success "$text"
        else
            printf "    ${T_RED}✗${T_RESET} %s\n      ${T_DIM}%s${T_RESET}\n" "$text" "$advice"
            bad=$((bad+1))
        fi
    done < <(health_checks)
    
    printf "\n"
    if [[ $bad -eq 0 ]]; then log_success "Everything looks good."; else log_warn "$bad problem(s) found. The Troubleshooter can fix most of them."; fi
    wait_key
}

run_repair() {
    run_repair_wizard
}

view_audit() {
    ui_draw_header_mini "Audit Log"
    local rows
    if ! rows=$(db_query "SELECT datetime(created_at, 'localtime') || '  ' || printf('%-18s', action) || ' ' || COALESCE(target,'') || CASE WHEN COALESCE(details,'') IN ('','CLI') THEN '' ELSE '  ' || substr(details,1,40) END FROM audit_logs ORDER BY id DESC LIMIT 15;" 2>/dev/null); then
        log_error "The database cannot be read."
    elif [[ -z "$rows" ]]; then
        log_info "No entries yet."
    else
        # Targets can come from failed logins, so never print control characters.
        printf '%s\n' "$rows" | tr -d '\000-\010\013-\037\177' | sed 's/^/    /'
    fi
    wait_key
}

tail_logs() {
    ui_draw_header_mini "Recent Logs"
    local out
    out=$({ journalctl -u wg-quick@wg0 -u docker --no-pager --no-hostname -n 15
            command -v docker &>/dev/null && docker logs --tail 15 samnet-wg-api 2>&1; } 2>/dev/null | hide_secrets | cut -c1-200)
    if [[ -n "$out" ]]; then printf '%s\n' "$out"; else log_warn "No log entries found."; fi
    wait_key
}

quick_bench() {
    ui_draw_header_mini "Quick Benchmark"
    
    local start=$(date +%s%N) end api
    if db_query "SELECT COUNT(*) FROM peers;" &>/dev/null; then
        end=$(date +%s%N)
        printf "  Database: %d ms\n" "$(( (end - start) / 1000000 ))"
    else
        printf "  Database: not readable\n"
    fi
    if api=$(curl -f -o /dev/null -s --max-time 5 -w '%{time_total}' "$(get_api_url)/health/live" 2>/dev/null); then
        printf "  API:      %s s\n" "$api"
    else
        printf "  API:      not running\n"
    fi
    wait_key
}

# ══════════════════════════════════════════════════════════════════════════════
# 10. POWER USER FEATURES
# ══════════════════════════════════════════════════════════════════════════════

readonly LOCK_FILE="/var/run/samnet-cli.lock"
readonly SNAPSHOT_DIR="/var/lib/samnet-wg/snapshots"

# Session Lock
acquire_session_lock() {
    # The kernel drops this lock when the program ends, so it is never stale.
    exec {SESSION_FD}>>"$LOCK_FILE" || return 1
    if ! flock -n "$SESSION_FD"; then
        log_error "Another session is running (PID: $(cat "$LOCK_FILE" 2>/dev/null))"
        exit 1
    fi
    echo $$ > "$LOCK_FILE"
}

# Command Palette (/ or P)
declare -a PALETTE_ACTIONS=(
    "status|Status Dashboard|screen_status"
    "peers|Manage Peers|screen_peers"
    "create|Create Peer|add_peer_wizard"
    "install|Install Menu|screen_install"
    "repair|Repair Wizard|run_repair_wizard"
    "diag|Export Diagnostics|export_diagnostics_bundle"
    "trouble|Troubleshooter|run_troubleshooter"
    "fwdiff|Firewall Diff|firewall_diff_viewer"
    "watch|Watch Mode|run_watch_mode"
    "health|Health Check|check_health"
    "logs|Recent Logs|tail_logs"
    "audit|Audit Log|view_audit"
    "about|About SamNet|show_about_screen"
    "quit|Exit|cleanup_exit 0"
)

# Enter runs the marked entry, so nothing listed above may change the system
# without asking first.
show_command_palette() {
    local filter="" action key label cmd selected count
    while true; do
        ui_draw_header_mini "Command Palette"
        printf "\n  ${C_DIM}Type to filter, Enter to run the marked entry, Esc to close${C_RESET}\n\n"
        printf "  ${C_CYAN}❯${C_RESET} ${C_WHITE}%s${C_RESET}${C_DIM}█${C_RESET}\n\n" "$filter"
        
        selected="" count=0
        for action in "${PALETTE_ACTIONS[@]}"; do
            IFS='|' read -r key label cmd <<< "$action"
            [[ "$key" == *"${filter,,}"* || "${label,,}" == *"${filter,,}"* ]] || continue
            count=$((count+1))
            [[ $count -eq 1 ]] && selected="$cmd"
            if [[ $count -le 8 ]]; then
                printf " %s${C_CYAN}%-10s${C_RESET} %s\n" "$([[ $count -eq 1 ]] && echo ">" || echo " ")" "$key" "$label"
            fi
        done
        [[ $count -eq 0 ]] && printf "  ${C_DIM}No match${C_RESET}\n"
        [[ $count -gt 8 ]] && printf "  ${C_DIM}... and %d more${C_RESET}\n" $((count-8))
        
        show_footer "[Enter] Run  [Esc] Cancel"
        
        IFS= read -rsn1 key || return
        case "$key" in
            $'\x1b') read -rsn2 -t 0.05 key; return ;; # also swallows the rest of an arrow key
            $'\x7f'|$'\b') filter="${filter%?}" ;;
            '') if [[ -n "$selected" ]]; then $selected; return; fi ;;
            [[:print:]]) filter+="$key" ;;
        esac
    done
}

# Filter: removes keys, passwords and public IP addresses from text.
hide_secrets() {
    sed -E \
        -e 's#(^|[^A-Za-z0-9+/])[A-Za-z0-9+/]{42,43}=?($|[^A-Za-z0-9+/=])#\1[KEY]\2#g' \
        -e 's#(^|[^A-Za-z0-9+/])[A-Za-z0-9+/]{42,43}=?($|[^A-Za-z0-9+/=])#\1[KEY]\2#g' \
        -e 's/((key|password|passwd|token|secret)[A-Za-z_]*"?[[:space:]]*[=:][[:space:]]*)("[^"]*"|[^[:space:],&]+)/\1[HIDDEN]/gI' \
        -e 's/([0-9a-f]{2}:){5}[0-9a-f]{2}/[MAC]/gI' \
        -e 's/(^|[^0-9a-f:])[23][0-9a-f]{3}:[0-9a-f:]*[0-9a-f:]/\1[PUBLIC-IPV6]/gI' |
    awk '{
        out = ""
        while (match($0, /[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/)) {
            ip = substr($0, RSTART, RLENGTH); split(ip, o, ".")
            private = o[1] == 10 || o[1] == 127 || o[1] == 0 || o[1] >= 224 || (o[1] == 192 && o[2] == 168) ||
                (o[1] == 172 && o[2] >= 16 && o[2] <= 31) || (o[1] == 169 && o[2] == 254) || (o[1] == 100 && o[2] >= 64 && o[2] <= 127)
            out = out substr($0, 1, RSTART - 1) (private ? ip : "[PUBLIC-IP]")
            $0 = substr($0, RSTART + RLENGTH)
        }
        print out $0
    }'
}

# Diagnostics Bundle Generator
export_diagnostics_bundle() {
    ui_draw_header_mini "Export Diagnostics Bundle"
    
    local id outfile dir f key
    id=$(date +%Y%m%d-%H%M%S)
    outfile="${HOME:-/root}/samnet-diag-$id.tar.gz"
    dir=$(mktemp -d) || { log_error "Cannot create a temporary folder."; wait_key; return 1; }
    log_info "Collecting..."
    
    {
        echo "Version: $SAMNET_VERSION"; echo "Created: $(date -Iseconds)"; uname -srm
        grep '^PRETTY_NAME=' /etc/os-release; echo; df -h; echo; free -h
    } > "$dir/system.txt" 2>/dev/null
    { ip addr; echo; ip route; } > "$dir/network.txt" 2>&1
    wg show > "$dir/wireguard.txt" 2>&1
    { nft list ruleset; echo; iptables -S; iptables -t nat -S; } > "$dir/firewall.txt" 2>&1
    {
        echo "database: $(db_health)"
        for key in firewall_mode listen_port subnet_cidr mtu dns_server api_port web_ui_enabled web_ui_mode; do
            echo "$key: $(db_get_config "$key")"
        done
        db_query "SELECT 'peers: ' || COUNT(*) || ', disabled: ' || COALESCE(SUM(disabled=1),0) FROM peers; SELECT 'users: ' || COUNT(*) FROM users;"
    } > "$dir/samnet.txt" 2>&1
    health_checks > "$dir/checks.txt" 2>&1
    {
        systemctl status wg-quick@wg0 --no-pager -n 0; echo
        journalctl -u wg-quick@wg0 --no-pager --no-hostname -n 100
    } > "$dir/wg-service.txt" 2>&1
    if command -v docker &>/dev/null; then
        { docker ps -a --filter name=samnet; echo; docker logs --tail 100 samnet-wg-api; } > "$dir/docker.txt" 2>&1
    fi
    
    for f in "$dir"/*.txt; do hide_secrets < "$f" > "$f.clean" && mv -f "$f.clean" "$f"; done
    if ( umask 077; tar -czf "$outfile" -C "$dir" . ); then
        log_success "Bundle created: $outfile"
        log_info "Keys, passwords and public IP addresses were removed."
        log_info "Logs can contain peer names. Look through the files before you share them."
    else
        log_error "The bundle could not be written to $outfile"
    fi
    rm -rf "${dir:?}"
    wait_key
}

# Troubleshooter Wizard
run_troubleshooter() {
    ui_draw_header_mini "Troubleshooter"
    log_info "Running checks..."
    printf "\n"
    
    local issues issue state text fix advice n=0 fixes=()
    mapfile -t issues < <(health_checks | grep '^bad|')
    if [[ ${#issues[@]} -eq 0 ]]; then
        log_success "All checks passed. No problems found."
        wait_key
        return
    fi
    
    log_warn "Found ${#issues[@]} problem(s):"
    printf "\n"
    for issue in "${issues[@]}"; do
        IFS='|' read -r state text fix advice <<< "$issue"
        n=$((n+1))
        printf "  ${C_RED}%d.${C_RESET} %s\n" "$n" "$text"
        if [[ -z "$fix" ]]; then
            printf "     ${C_DIM}You need to do this: %s${C_RESET}\n\n" "$advice"
        else
            printf "     ${C_DIM}Can be fixed here${C_RESET}\n\n"
            [[ " ${fixes[*]} " == *" $fix "* ]] || fixes+=("$fix")
        fi
    done
    
    if [[ ${#fixes[@]} -eq 0 ]] || ! confirm "Fix what can be fixed here?"; then
        wait_key
        return
    fi
    printf "\n"
    PEER_ERR=""
    for fix in "${fixes[@]}"; do "$fix" || log_error "A fix did not work. ${PEER_ERR:-}"; done
    
    printf "\n"
    log_info "Checking again..."
    mapfile -t issues < <(health_checks | grep '^bad|')
    if [[ ${#issues[@]} -eq 0 ]]; then
        log_success "All problems are fixed."
    else
        log_warn "${#issues[@]} problem(s) left:"
        for issue in "${issues[@]}"; do
            IFS='|' read -r state text fix advice <<< "$issue"
            printf "    - %s\n      ${C_DIM}%s${C_RESET}\n" "$text" "$advice"
        done
    fi
    wait_key
}

# Compares the rules that the settings ask for with the loaded ones.
firewall_diff_viewer() {
    local mode diff c snap
    ui_draw_header_mini "Firewall Check"
    mode=$(get_firewall_mode)
    printf "  Mode: ${C_CYAN}%s${C_RESET}\n\n" "$mode"
    
    if nft list table ip samnet-nat &>/dev/null; then log_success "NAT rules for the VPN are loaded"
    else log_error "NAT rules for the VPN are missing, clients have no internet"; fi
    if [[ "$mode" == "samnet" ]]; then
        # Lines with "-" are missing, lines with "+" are there twice.
        diff=$(comm -3 <(fw_user_rules | fw_ports_ruleset | grep -E ' (accept|drop|reject)( |$)' | sed 's/^[ \t]*//' | sort -u) \
                       <(nft list chain inet samnet-ports input 2>/dev/null | grep -E ' (accept|drop|reject)( |$)' | sed 's/^[ \t]*//' | sort) |
               sed 's/^\t/+ /; t; s/^/- /')
        if [[ -z "$diff" ]]; then log_success "The port rules are loaded as planned"
        else
            log_warn "The loaded port rules differ (- missing, + double):"
            sed 's/^/      /' <<< "$diff"
        fi
        [[ -s "$FW_PORTS_FILE" ]] || log_error "$FW_PORTS_FILE is missing, so the ports are open after a restart"
    fi
    
    printf "\n"
    menu_option "A" "Apply" "Load the planned rules now"
    menu_option "S" "Save snapshot" "Write all current rules to a file"
    menu_option "B" "Back" ""
    printf "\n${C_CYAN}❯${C_RESET} "
    c=$(read_key_static)
    case "${c^^}" in
        A) printf "\n"; apply_firewall; wait_key ;;
        S)
            snap="$SNAPSHOT_DIR/fw-$(date +%Y%m%d-%H%M%S).nft"
            if ( umask 077; mkdir -p "$SNAPSHOT_DIR" && nft list ruleset > "$snap" ); then log_success "Saved: $snap"
            else log_error "Could not write $snap"; fi
            wait_key
            ;;
    esac
}

# Fill settings that the database lost, from the files that are still there.
# Never guesses the firewall: samnet mode only if its port filter already exists.
settings_from_files() {
    local f v cidr="" port host="" dns="" client_port=""
    config_fill() { [[ -z "$2" || -n "$(db_get_config "$1")" ]] || db_set_config "$1" "$2"; }

    v=$(conf_get "$WG_CONF" Address); v="${v%%,*}"; valid_cidr "$v" && cidr="$v"
    for f in "$CLIENT_DIR"/*.conf; do
        [[ -e "$f" ]] || continue
        # Clients made by v1.0.4 and older carry the subnet size.
        v=$(conf_get "$f" Address); v="${v%%,*}"; [[ -z "$cidr" ]] && valid_cidr "$v" && cidr="$v"
        v=$(conf_get "$f" Endpoint)
        if [[ -z "$host" ]] && valid_endpoint_host "${v%:*}"; then host="${v%:*}"; client_port="${v##*:}"; fi
        [[ -z "$dns" ]] && dns=$(conf_get "$f" DNS)
    done
    port=$(conf_get "$WG_CONF" ListenPort); port="${port:-$client_port}"
    [[ -n "$(db_get_config subnet_cidr)" || -n "$cidr" ]] && [[ -n "$(db_get_config listen_port)" || "$port" =~ ^[0-9]{1,5}$ ]] || return 1

    config_fill subnet_cidr "$([[ -n "$cidr" ]] && subnet_network "$cidr")"
    config_fill listen_port "$port"
    config_fill mtu "$(conf_get "$WG_CONF" MTU)"
    config_fill dns_server "$dns"
    if [[ -z "$(db_get_config endpoint_hostname)" ]]; then
        if valid_ipv4 "$host"; then config_fill wan_ip "$host"; else config_fill endpoint_hostname "$host"; fi
    fi
    if [[ -f /etc/samnet-ports.nft ]] || nft list table inet samnet-ports &>/dev/null; then config_fill firewall_mode samnet
    else config_fill firewall_mode external; fi
    if ui_container_running; then config_fill web_ui_enabled true; fi
    config_fill api_port "$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' samnet-wg-api 2>/dev/null | sed -n 's/^PORT=//p')"
    unset -f config_fill
}

# Asks before anything is rebuilt. Returns 1 when the repair must not go on.
repair_database() {
    local state="$1" files saved
    files=$(find "$CLIENT_DIR" -maxdepth 1 -name '*.conf' 2>/dev/null | wc -l)
    case "$state" in
        busy) log_error "The database is locked by another program. Try again in a minute."; return 1 ;;
        unset)
            # Also the state after a lost database, once the peers were read back in.
            log_warn "The database has peers, but no network settings."
            log_info "If limits, expiry dates or the login are gone too, stop here and restore a backup (Peers > Maintenance)."
            confirm "Take the settings from wg0.conf and the client files?" || return 1
            settings_from_files && return 0
            log_error "The subnet or port cannot be found in the files. Run Install from the main menu."
            return 1 ;;
        missing) log_warn "The database is missing or empty." ;;
        corrupt) log_warn "The database is damaged and cannot be read." ;;
    esac
    log_info "If you have a backup, stop here and restore it (Peers > Maintenance)."
    log_info "Without a backup, SamNet can rebuild it from wg0.conf and $files client file(s)."
    log_info "Lost in that case: Web UI login, data limits, expiry dates, usage and history."
    confirm "Rebuild the database from the files?" || return 1

    if [[ "$state" == "corrupt" ]]; then
        saved="$DB_PATH.damaged-$(date +%Y%m%d-%H%M%S)"
        # The API must not keep writing to the file that is moved away.
        docker stop samnet-wg-api &>/dev/null
        mv "$DB_PATH" "$saved" || { log_error "The damaged database could not be moved."; return 1; }
        rm -f "${DB_PATH:?}-wal" "${DB_PATH:?}-shm"
        log_info "The damaged file was kept: $saved"
    fi
    ensure_db_init
    if ! settings_from_files; then
        log_error "The subnet or port cannot be found in the files. Run Install from the main menu."
        return 1
    fi
}

repair_step() { # repair_step TEXT COMMAND [ARGS]
    log_step "$1"; shift
    PEER_ERR=""
    if "$@"; then log_success "Done"; return 0; fi
    log_error "Failed. ${PEER_ERR:-}"
    REPAIR_FAILED=$((REPAIR_FAILED+1))
}

repair_wireguard() {
    if wg_is_up; then wg_apply; else ensure_wg_up; fi
}

repair_containers() {
    docker info &>/dev/null || fix_docker || return 1
    docker image inspect samnet-wg/api:latest &>/dev/null || build_images || return 1
    start_api_container || return 1
    [[ "$(db_get_config web_ui_enabled)" != "true" ]] || start_ui_container
}

run_repair_wizard() {
    ui_draw_header_mini "Repair Wizard"
    local REPAIR_FAILED=0 state
    
    printf "  This will, in this order:\n"
    printf "  1. check the database\n  2. bring client files, database and wg0.conf in step\n"
    printf "  3. restore the startup services and scheduled jobs\n  4. reload the SamNet firewall rules\n"
    printf "  5. load the config into WireGuard, or start it\n  6. start the API and Web UI, if they are installed\n\n"
    printf "  ${C_DIM}Peers stay connected. The old wg0.conf is kept as wg0.conf.bak.${C_RESET}\n\n"
    if ! confirm "Proceed with repair?"; then
        log_info "Cancelled."
        wait_key
        return
    fi
    printf "\n"
    
    if [[ ! -f "$WG_CONF" && ! -s /etc/wireguard/privatekey ]]; then
        log_error "SamNet is not installed on this server. Run Install from the main menu."
        wait_key
        return 1
    fi
    state=$(db_health)
    if [[ "$state" != "ok" ]] && ! repair_database "$state"; then
        log_warn "Repair stopped. WireGuard and the firewall were not changed."
        wait_key
        return 1
    fi
    log_success "Database is readable"
    
    [[ -f "$WG_CONF" ]] && cp -p "$WG_CONF" "$WG_CONF.bak"
    repair_step "Peers and wg0.conf" fix_peers_sync
    repair_step "Startup services and jobs" ensure_system_integration
    repair_step "Firewall" apply_firewall
    repair_step "WireGuard" repair_wireguard
    api_is_deployed && repair_step "API and Web UI" repair_containers
    
    printf "\n"
    if [[ $REPAIR_FAILED -eq 0 ]]; then log_success "Repair complete."
    else log_warn "Repair finished, but $REPAIR_FAILED step(s) failed. See the messages above."; fi
    if [[ "$(db_query "SELECT COUNT(*) FROM users;" 2>/dev/null)" == "0" ]] && api_is_deployed; then
        log_info "Create a new Web UI login with: samnet --reset-password"
    fi
    wait_key
}

# Watch Mode (low-overhead health dashboard)
draw_watch() {
    local online total state
    ui_draw_header_mini "Watch Mode"
    if wg_is_up; then status_line "$T_GREEN" "WireGuard" "up"; else status_line "$T_RED" "WireGuard" "down"; fi
    if api_is_deployed; then
        if curl -sf --max-time 1 "$(get_api_url)/health/live" &>/dev/null; then status_line "$T_GREEN" "API" "answers"
        else status_line "$T_RED" "API" "does not answer"; fi
    fi
    read -r online total < <(scan_peers | awk -F'|' '{ n++; o += ($4 == "ONLINE") } END { print o+0, n+0 }')
    status_line "$T_CYAN" "Peers" "$online online of $total"
    printf "\n"
    for state in "CPU|$(get_cpu_usage)" "Memory|$(get_mem_usage)" "Disk|$(df -P / 2>/dev/null | awk 'NR==2 {print $5}')"; do
        online="${state#*|}"; online="${online%%[.,%]*}"
        [[ "$online" =~ ^[0-9]+$ ]] || continue
        printf "      ${T_WHITE}%-12s${T_RESET} %s %3d%%\n" "${state%%|*}" "$(ui_bar "$online" 30)" "$online"
    done
    ui_draw_footer "Refreshes every 5s   Press any key to go back"
}

run_watch_mode() { until ui_menu draw_watch 5; do :; done; }

ddns_get() { db_query "SELECT COALESCE(json_extract(config, '\$.$1'), '') FROM feature_flags WHERE key='ddns' AND json_valid(config);" 2>/dev/null; }

# ddns_save ENABLED JSON: the row that the API's DDNS worker reads.
# A client address that came from the old DDNS name is cleared; the worker sets
# the new one after its first successful update.
ddns_save() {
    local old new; old=$(ddns_get domain)
    [[ "$(ddns_get provider)" == "duckdns" && -n "$old" ]] && old="${old%.duckdns.org}.duckdns.org"
    db_exec "INSERT OR REPLACE INTO feature_flags (key, enabled, config) VALUES ('ddns', $1, '$(sanitize_input "$2")');" || return 1
    new=$(ddns_get domain)
    if [[ -n "$old" && "$new" != "$old" && "$(db_get_config endpoint_hostname)" == "$old" ]]; then db_set_config endpoint_hostname ""; fi
}

# The worker lives in the API container. A restart makes it check at once.
ddns_apply() {
    if docker restart samnet-wg-api &>/dev/null; then
        log_success "The API was restarted and updates the address within a minute."
        log_info "Check the result in the Web UI, or in the command palette under Recent Logs."
    else
        log_warn "The settings are saved, but DDNS only works while the API container runs."
        log_info "Start it with: samnet --rebuild"
    fi
}

# DDNS Configuration Wizard
configure_ddns() {
    ui_draw_header_mini "DDNS Setup"
    
    log_info "Dynamic DNS keeps your VPN reachable when your home IP changes."
    printf "\n"
    
    local provider domain="" token="" webhook="" choice json
    if [[ "$(db_query "SELECT COALESCE(enabled,0) FROM feature_flags WHERE key='ddns';" 2>/dev/null)" == "1" ]]; then
        printf "  Status:   ${C_GREEN}● ON${C_RESET}\n"
        printf "  Provider: ${C_WHITE}%s${C_RESET}\n" "$(ddns_get provider)"
        printf "  Domain:   ${C_WHITE}%s${C_RESET}\n\n" "$(ddns_get domain)"
        if ! confirm "Change the DDNS settings?"; then
            if confirm "Turn DDNS off?"; then
                if ddns_save 0 "{}"; then
                    docker restart samnet-wg-api &>/dev/null
                    log_success "DDNS is off."
                    log_info "Existing clients that use the DDNS name keep it."
                else
                    log_error "The settings could not be saved."
                fi
            fi
            wait_key
            return
        fi
        printf "\n"
    else
        printf "  Status:   ${C_DIM}● OFF${C_RESET}\n\n"
    fi
    
    printf "  ${C_BOLD}Select Provider:${C_RESET}\n"
    printf "    ${C_CYAN}[1]${C_RESET} DuckDNS      ${C_DIM}(free: create a domain at duckdns.org and copy the token)${C_RESET}\n"
    printf "    ${C_CYAN}[2]${C_RESET} Cloudflare   ${C_DIM}(API token with the permission Zone:DNS:Edit)${C_RESET}\n"
    printf "    ${C_CYAN}[3]${C_RESET} Custom URL   ${C_DIM}(gets a POST with your IP as JSON)${C_RESET}\n\n"
    choice=$(prompt "Select [1-3]")
    case "$choice" in
        1|2)
            if [[ "$choice" == "1" ]]; then
                provider="duckdns"
                domain=$(prompt "Domain (e.g. mysite.duckdns.org)")
                domain="${domain,,}"; [[ -n "$domain" ]] && domain="${domain%.duckdns.org}.duckdns.org"
            else
                provider="cloudflare"
                domain=$(prompt "Domain (e.g. vpn.example.com)"); domain="${domain,,}"
            fi
            if valid_ipv4 "$domain" || ! valid_endpoint_host "$domain"; then log_error "That is not a valid domain name."; wait_key; return; fi
            token=$(prompt "Token")
            if ! [[ "$token" =~ ^[A-Za-z0-9._~+/=-]+$ ]]; then log_error "The token is empty or has characters that a token cannot have."; wait_key; return; fi
            ;;
        3)
            provider="webhook"
            webhook=$(prompt "URL (https://...)")
            if ! [[ "$webhook" =~ ^https?://[^[:space:]\"\\]+$ ]]; then log_error "That is not a valid http(s) URL."; wait_key; return; fi
            ;;
        *) log_error "Invalid selection."; wait_key; return ;;
    esac
    
    # The checks above leave no character that needs escaping in JSON.
    json="{\"provider\":\"$provider\",\"domain\":\"$domain\",\"token\":\"$token\",\"webhook_url\":\"$webhook\",\"interval_minutes\":5}"
    if ddns_save 1 "$json"; then
        log_success "DDNS settings saved."
        ddns_apply
    else
        log_error "The settings could not be saved. The database is busy or damaged."
    fi
    wait_key
}

# ══════════════════════════════════════════════════════════════════════════════
# 11. MAIN MENU SCREENS
# ══════════════════════════════════════════════════════════════════════════════

# Status Dashboard Screen
# Peers that need a look: over or near the limit, or about to expire. TEXT per line.
peers_attention() {
    db_query "SELECT CASE
            WHEN COALESCE(disabled,0)=1 AND disabled_reason='limit' THEN 'R|' || name || '|used up its ' || data_limit_gb || ' GB'
            WHEN data_limit_gb > 0 AND used >= data_limit_gb*858993459.2 THEN 'Y|' || name || '|used ' || CAST(used*100/(data_limit_gb*1073741824.0) AS INTEGER) || '% of ' || data_limit_gb || ' GB'
            ELSE 'Y|' || name || '|expires ' || datetime(expires_at,'unixepoch','localtime') END
        FROM (SELECT *, COALESCE(total_rx_bytes,0)+COALESCE(total_tx_bytes,0) AS used FROM peers)
        WHERE (COALESCE(disabled,0)=1 AND disabled_reason='limit')
           OR (COALESCE(disabled,0)=0 AND data_limit_gb > 0 AND used >= data_limit_gb*858993459.2)
           OR (typeof(expires_at)='integer' AND expires_at < strftime('%s','now')+3*86400)
        ORDER BY 1 LIMIT 6;" 2>/dev/null
}

# status_line COLOR LABEL TEXT
status_line() { printf "    %s●%s ${T_WHITE}%-12s${T_RESET} %s\n" "$1" "$T_RESET" "$2" "$3"; }

draw_status() {
    local online total off rows color name text n
    ui_draw_header_mini "Status Dashboard"
    if wg_is_up; then status_line "$T_GREEN" "WireGuard" "up, UDP port $(wg show wg0 listen-port 2>/dev/null)"
    else status_line "$T_RED" "WireGuard" "down"; fi
    if docker ps --format '{{.Names}}' 2>/dev/null | grep -qx "samnet-wg-api"; then status_line "$T_GREEN" "API" "running"
    elif api_is_deployed; then status_line "$T_RED" "API" "installed, but not running"
    else status_line "$T_GRAY" "API" "not installed"; fi
    if ui_container_running; then status_line "$T_GREEN" "Web UI" "$(get_ui_url)"
    elif [[ "$(db_get_config web_ui_enabled)" == "true" ]]; then status_line "$T_RED" "Web UI" "enabled, but not running"
    else status_line "$T_GRAY" "Web UI" "off"; fi
    status_line "$T_GRAY" "Firewall" "$(get_firewall_mode) mode"

    rows=$(scan_peers)
    read -r online total off < <(awk -F'|' 'NF { n++; o += ($4 == "ONLINE"); d += ($4 == "DISABLED" || $4 == "OVER LIMIT") } END { print o+0, n+0, d+0 }' <<< "$rows")
    status_line "$([[ $online -gt 0 ]] && echo "$T_GREEN" || echo "$T_GRAY")" "Peers" "$online online, $total in total, $off disabled"

    printf "\n    ${T_CYAN}${T_BOLD}Network${T_RESET}\n"
    ui_kv "Subnet" "$(get_subnet_cidr)"
    ui_kv "Clients dial" "$(get_endpoint_host 2>/dev/null || echo unknown):$(get_listen_port)"
    ui_kv "Public key" "$(wg show wg0 public-key 2>/dev/null || echo "-")"

    printf "\n    ${T_CYAN}${T_BOLD}Online now${T_RESET}\n"
    n=$((TERM_ROWS - 27)); [[ $n -ge 3 ]] || n=3
    if [[ $online -eq 0 ]]; then printf "    ${T_MUTED}Nobody. A peer counts as online for 3 minutes after its last handshake.${T_RESET}\n"
    else awk -F'|' -v n="$n" -v g="$T_GREEN" -v r="$T_RESET" '$4 == "ONLINE" { if (++i <= n) { sub(/\/.*/, "", $2); printf "    %s●%s %-32s %s\n", g, r, $1, $2 } } END { if (i > n) printf "    ... and %d more\n", i - n }' <<< "$rows"; fi

    text=$(peers_attention)
    if [[ -n "$text" ]]; then
        printf "\n    ${T_YELLOW}${T_BOLD}Needs attention${T_RESET}\n"
        while IFS='|' read -r color name text; do
            printf "    %s●%s %-32s %s\n" "$([[ "$color" == R ]] && echo "$T_RED" || echo "$T_YELLOW")" "$T_RESET" "$name" "$text"
        done <<< "$text"
    fi
    ui_draw_footer "Refreshes every 5s   [R] Refresh  [B] Back"
}

# Status Dashboard Screen
screen_status() {
    while true; do
        ui_menu draw_status 5
        case "$KEY" in
            b|B|q|Q|$'\x1b') return ;;
        esac
    done
}

# Manage Peers Screen
draw_peers() {
    local online total off
    read -r online total off < <(scan_peers | awk -F'|' '{ n++; o += ($4 == "ONLINE"); d += ($4 == "DISABLED" || $4 == "OVER LIMIT") } END { print o+0, n+0, d+0 }')
    ui_draw_header_mini "Peer Management"
    printf "    ${T_WHITE}Peers:${T_RESET} ${T_GREEN}%s${T_RESET}  ${T_MUTED}(%s online, %s disabled)${T_RESET}   ${T_WHITE}Subnet:${T_RESET} ${T_CYAN}%s${T_RESET}\n\n" "$total" "$online" "$off" "$(get_subnet_cidr)"
    menu_option "1" "Add Permanent Peer" "One device, no end date"
    menu_option "2" "Add Temporary Peer" "Deleted by itself after some days"
    menu_option "3" "Add Bulk Peers" "Several at once"
    menu_option "4" "List Peers" "Choose a peer to see and change everything"
    menu_option "5" "View Usage" "Data used per peer"
    menu_option "6" "Set Data Limit" "In total or per month"
    menu_option "7" "Remove Peer" "One, or all that match a pattern"
    menu_option "8" "Bulk Remove" "Mark several in a list"
    menu_option "9" "Show QR Code" "Scan it with the WireGuard app"
    menu_option "R" "Rename Peer" "Its keys stay the same"
    menu_option "D" "Enable/Disable" "Block a device without deleting it"
    menu_option "K" "Rotate Keys" "New keys for a lost or stolen device"
    menu_option "M" "Maintenance" "Backup and restore"
    printf "\n"
    menu_option "B" "Back" ""
    ui_menu_footer
}

screen_peers() {
    reconcile_db_with_files &>/dev/null
    while true; do
        ui_menu draw_peers
        case "$KEY" in
            1) add_peer_wizard ;;
            2) add_temp_peer_wizard ;;
            3) add_bulk_peers_wizard ;;
            4) list_peers_screen ;;
            5) view_usage_screen ;;
            6) set_data_limit_wizard ;;
            7) remove_peer_wizard ;;
            8) remove_bulk_peers_wizard ;;
            9) show_qr_wizard ;;
            r|R) rename_peer_wizard ;;
            d|D) toggle_peer_status_wizard ;;
            k|K) rotate_peer_keys_wizard ;;
            m|M) screen_maintenance ;;
            "") ;; # Timeout - loop continues and refreshes
            b|B|q|Q|$'\x1b') return ;;
        esac
    done
}

# pick_peer TITLE NAME [TEXT...]: let the user choose a peer, unless NAME is given.
# Sets PICKED_NAME and PICKED_STATUS. Returns 1 when nothing was chosen.
pick_peer() {
    local title="$1" name="$2" i; shift 2
    PICKED_NAME="" PICKED_STATUS=""
    load_peer_rows
    if [[ -z "$name" ]]; then
        PAGER_PAGE=0
        PAGER_INTRO=("$@"); [[ $# -eq 0 ]] || PAGER_INTRO+=("")
        peer_pager one "$title" "$(printf '%-16s %s' IP STATUS)" || return 1
        name="${PICKED[0]}"
    fi
    for i in "${!ROW_NAME[@]}"; do
        [[ "${ROW_NAME[i]}" == "$name" ]] || continue
        PICKED_NAME="$name" PICKED_STATUS="${ROW_STATUS[i]}"
        ui_draw_header_mini "$title: $name"
        [[ $# -eq 0 ]] || printf "    %s\n" "$@" ""
        return 0
    done
    log_error "Peer '$name' does not exist."; wait_key
    return 1
}

# Config and QR code of one peer, from the client file. Scrolls when too long.
show_client_config() {
    local file="$CLIENT_DIR/$1.conf" pager=(cat)
    [[ -f "$file" ]] || { log_error "There is no client file for '$1'."; return 1; }
    [[ -t 1 ]] && command -v less &>/dev/null && pager=(less -R -K -P "Scroll with the arrow keys, press Q to continue")
    { printf 'File: %s\n\n' "$file"; cat "$file"; echo; qrencode -t UTF8 -r "$file"; } | "${pager[@]}"
}

# Rotate Peer Keys Wizard. This and the next two take a peer NAME, or ask for one.
rotate_peer_keys_wizard() {
    pick_peer "Rotate Keys" "${1:-}" "New keys for a lost or stolen device. Address, limits and expiry stay the same." \
        "The device is disconnected at once and needs the new QR code or config." || return
    
    if confirm "Make new keys for '$PICKED_NAME'?"; then
        if peer_rotate_core "$PICKED_NAME"; then
            log_success "'$PICKED_NAME' has new keys. The old config no longer works."
            [[ "$PICKED_STATUS" == "DISABLED" || "$PICKED_STATUS" == "OVER LIMIT" ]] && log_info "The peer is still disabled."
            wait_key "Press any key to show the new config and QR code..."
            show_client_config "$PICKED_NAME"
        else
            log_error "Key rotation failed: ${PEER_ERR:-wg0.conf could not be written}. The Repair Wizard brings everything back in step."
        fi
    fi
    wait_key
}

# Rename Peer Wizard
rename_peer_wizard() {
    pick_peer "Rename Peer" "${1:-}" || return
    
    local new_name; new_name=$(ui_prompt "New name for '$PICKED_NAME'")
    [[ -z "$new_name" ]] && return
    if ui_confirm "Rename '$PICKED_NAME' to '$new_name'?"; then
        if peer_rename_core "$PICKED_NAME" "$new_name"; then
            log_success "Renamed to '$new_name'."; PICKED_NAME="$new_name"
        else
            log_error "Not renamed: $PEER_ERR"
        fi
    fi
    wait_key
}

peer_over_limit() {
    [[ "$(db_query "SELECT 1 FROM peers WHERE name='$(sanitize_input "$1")' AND data_limit_gb > 0 AND COALESCE(total_rx_bytes,0)+COALESCE(total_tx_bytes,0) >= data_limit_gb*1073741824;")" == "1" ]]
}

# Toggle Enable/Disable Wizard
toggle_peer_status_wizard() {
    pick_peer "Enable/Disable Peer" "${1:-}" || return
    
    if [[ "$PICKED_STATUS" != "DISABLED" && "$PICKED_STATUS" != "OVER LIMIT" ]]; then
        if ui_confirm "Disable '$PICKED_NAME'?"; then
            if peer_set_enabled "$PICKED_NAME" 0; then log_success "Disabled peer '$PICKED_NAME'."
            else log_error "Disabling failed: ${PEER_ERR:-wg0.conf could not be written}. The Repair Wizard brings everything back in step."; fi
        fi
        wait_key
        return
    fi
    
    if peer_over_limit "$PICKED_NAME"; then
        # Without a reset the limit check would disable the peer again within minutes.
        log_warn "'$PICKED_NAME' has used up its data limit."
        log_info "To keep the usage count, raise the limit instead (Set Data Limit)."
        ui_confirm "Set the used data back to zero and enable the peer?" || { wait_key; return; }
        if ! peer_usage_reset "$PICKED_NAME"; then
            log_error "Not enabled: $PEER_ERR"
            wait_key
            return
        fi
    elif ! ui_confirm "Enable '$PICKED_NAME'?"; then
        wait_key
        return
    fi
    if peer_set_enabled "$PICKED_NAME" 1; then log_success "Enabled peer '$PICKED_NAME'."
    else log_error "Enabling failed: ${PEER_ERR:-wg0.conf could not be written}. The Repair Wizard brings everything back in step."; fi
    wait_key
}

# Ask for the public address when it is not known. Clients need it to connect.
ask_endpoint_host() {
    local host
    get_endpoint_host >/dev/null && return 0
    log_warn "The public address of this server is not known."
    host=$(ui_prompt "Public IPv4 address or domain")
    if valid_ipv4 "$host"; then db_set_config "wan_ip" "$host"
    elif valid_endpoint_host "$host"; then db_set_config "endpoint_hostname" "$host"
    else log_error "That is not a valid IPv4 address or domain."; return 1; fi
}

# Add Peer Wizard
add_peer_wizard() {
    ui_draw_header_mini "Add New Peer"
    
    local name ip
    name=$(ui_prompt "Peer name (e.g., phone, laptop)")
    [[ -z "$name" ]] && return
    if ! valid_peer_name "$name"; then
        log_error "Invalid name. Use letters, numbers, - and _ (max 32)."
        wait_key
        return
    fi
    if peer_exists "$name"; then
        log_error "Peer '$name' already exists."
        log_info "For a new QR code use Rotate Keys, or remove the old peer first."
        wait_key
        return
    fi
    ask_endpoint_host || { wait_key; return; }
    
    while true; do
        ip=$(ui_prompt "Address in $(get_subnet_cidr), e.g. .5 (Enter for automatic)")
        peer_add_core "$name" "$ip" && break
        log_error "$PEER_ERR"
        # Only a wrong address is worth another try.
        [[ -n "$ip" ]] || { wait_key; return; }
    done
    
    log_success "Peer '$name' created with address $PEER_IP"
    wg_is_up || log_warn "WireGuard is not running. The peer can connect as soon as it is started."
    wait_key "Press any key to show the config and QR code..."
    show_client_config "$name"
    wait_key
}

# ─── Shared parts of the peer screens ─────────────────────────────────────────

# Rows for peer_pager, filled by the caller: name and the text shown next to it.
ROW_NAME=() ROW_TEXT=() ROW_STATUS=()
PICKED=()      # names chosen in the last peer_pager
PAGER_PAGE=0   # page shown last; set to 0 before opening a new list
PAGER_INTRO=() # lines to show above the next list

# awk function: bytes to a short readable size.
readonly AWK_SIZE='function size(b,  i, u) { split("B KB MB GB TB PB", u, " "); for (i = 1; b >= 1024 && i < 6; i++) b /= 1024; return sprintf(i == 1 ? "%d%s" : "%.1f%s", b, u[i]) }'

fmt_bytes() { awk -v b="${1:-0}" "$AWK_SIZE"' BEGIN { print size(b) }'; }

# Usage per peer: NAME|BYTES|USED|LIMIT|LEFT|STATUS
usage_table() {
    db_query "SELECT name, COALESCE(total_rx_bytes,0)+COALESCE(total_tx_bytes,0), COALESCE(data_limit_gb,0), COALESCE(disabled,0), COALESCE(disabled_reason,''), COALESCE(limit_period,'') FROM peers ORDER BY name;" |
    awk -F'|' "$AWK_SIZE"' {
        max = $3 * 1073741824; lim = "none"; left = "-"; st = "OK"
        if (max > 0) {
            lim = $3 "GB" ($6 == "monthly" ? "/mo" : ""); left = size(max > $2 ? max - $2 : 0)
            st = $2 >= max ? "OVER LIMIT" : int($2 * 100 / max) "%"
        }
        if ($4 == 1) st = $5 == "limit" ? "OVER LIMIT" : "DISABLED"
        print $1 "|" $2 "|" size($2) "|" lim "|" left "|" st
    }'
}

load_peer_rows() {
    local n ip src st text color
    ROW_NAME=() ROW_TEXT=() ROW_STATUS=()
    while IFS='|' read -r n ip src st; do
        [[ -n "$n" ]] || continue
        case "$st" in ONLINE) color="$T_GREEN" ;; "OVER LIMIT") color="$T_RED" ;; DISABLED) color="$T_YELLOW" ;; *) color="$T_MUTED" ;; esac
        printf -v text '%-16s %s%s%s' "${ip%%/*}" "$color" "$st" "$T_RESET"
        ROW_NAME+=("$n"); ROW_TEXT+=("$text"); ROW_STATUS+=("$st")
    done < <(scan_peers)
}

# parse_selection INPUT MAX: prints zero-based indexes, one per line.
# Accepts "3", "1 4 7", "1,4", "2-9" and "all". Any wrong part fails the whole input.
parse_selection() {
    local input="${1//,/ }" max="$2" part a b
    local -a parts; local -A seen=()
    read -ra parts <<< "$input"
    [[ ${#parts[@]} -gt 0 ]] || return 1
    [[ "${input,,}" =~ ^\ *all\ *$ ]] && parts=("1-$max")
    for part in "${parts[@]}"; do
        [[ "$part" =~ ^([0-9]{1,6})(-([0-9]{1,6}))?$ ]] || return 1
        a=$((10#${BASH_REMATCH[1]})); b=$((10#${BASH_REMATCH[3]:-$a}))
        (( a >= 1 && a <= b && b <= max )) || return 1
        for (( ; a <= b; a++ )); do seen[$((a-1))]=1; done
    done
    printf '%s\n' "${!seen[@]}" | sort -n
}

# peer_pager one|many TITLE COLUMNS: choose from ROW_NAME/ROW_TEXT, with the arrow
# keys and Enter or by number. With "many" the space bar marks several.
# Sets PICKED and returns 0, or returns 1 for "back" and at the end of input.
peer_pager() {
    local mode="$1" title="$2" columns="$3" total=${#ROW_NAME[@]} intro=("${PAGER_INTRO[@]}")
    local size pages i row input="" filter="" message="" chosen="" hint="Number" width=12 cur=-1 out line rc
    local -a view=(); local -A marked=()
    PICKED=() PAGER_INTRO=()
    if [[ $total -eq 0 ]]; then
        ui_draw_header_mini "$title"
        log_info "No peers found."
        wait_key
        return 1
    fi
    [[ "$mode" == "many" ]] && hint="Numbers (1 4 7, 2-9 or all)"
    for i in "${!ROW_NAME[@]}"; do view+=("$i"); (( ${#ROW_NAME[i]} > width )) && width=${#ROW_NAME[i]}; done
    while true; do
        get_term_size
        size=$((TERM_ROWS - 10 - ${#intro[@]})); (( size >= 3 )) || size=3
        pages=$(( (${#view[@]} + size - 1) / size )); (( pages > 0 )) || pages=1
        (( cur < 0 )) || PAGER_PAGE=$((cur / size))
        (( PAGER_PAGE < pages )) || PAGER_PAGE=$((pages - 1))
        out=$(
            UI_FRAME=1
            ui_draw_header_mini "$title (${#view[@]}$([[ -z "$filter" ]] || echo " of $total with '$filter'"), page $((PAGER_PAGE + 1)) of $pages)"
            for line in "${intro[@]}"; do printf "    %s\n" "$line"; done
            printf "    ${T_MUTED}%5s  %-${width}s  %s${T_RESET}\n" "#" "NAME" "$columns"
            for (( i = PAGER_PAGE * size; i < ${#view[@]} && i < (PAGER_PAGE + 1) * size; i++ )); do
                row=${view[i]}
                printf -v line "    %s${T_CYAN}%4d${T_RESET}  ${T_WHITE}%-${width}s${T_RESET}  %s" \
                    "$([[ -n "${marked[$row]:-}" ]] && echo "$T_GREEN✓$T_RESET" || echo " ")" "$((row + 1))" "${ROW_NAME[row]}" "${ROW_TEXT[row]}"
                if (( i == cur )); then ui_marked "$line"; printf '\n'; else printf '%s\n' "$line"; fi
            done
            [[ ${#view[@]} -gt 0 ]] || log_warn "No peer matches '$filter'."
            printf "\n    ${T_MUTED}↑ ↓ Enter$([[ "$mode" == "many" ]] && echo "  Space Mark")  [/] Search  [N] Next  [P] Previous  [B] Back${T_RESET}\n"
            if [[ -n "$message" ]]; then log_error "$message" 2>&1; else printf '\n'; fi
            if [[ "$input" == /* ]]; then printf "    ${T_CYAN}❯${T_RESET} Part of the name: %s" "${input#/}"
            else
                [[ ${#marked[@]} -eq 0 ]] || printf "    ${T_GREEN}%d marked${T_RESET}" "${#marked[@]}"
                printf "    ${T_CYAN}❯${T_RESET} %s: %s" "$hint" "$input"
            fi
        )
        printf '%s' $'\033[?7l\033[H\033[2K'"${out//$'\n'/$'\n\033[2K'}"$'\033[J\033[?7h'
        ui_get_key; rc=$?; message=""
        printf '\n'
        if (( rc == 2 )); then return 1; fi

        case "$KEY" in
            UP)   if (( ${#view[@]} > 0 )); then
                      if (( cur < 0 )); then cur=$((PAGER_PAGE * size)); else cur=$(( (cur + ${#view[@]} - 1) % ${#view[@]} )); fi
                  fi; continue ;;
            DOWN) if (( ${#view[@]} > 0 )); then
                      if (( cur < 0 )); then cur=$((PAGER_PAGE * size)); else cur=$(( (cur + 1) % ${#view[@]} )); fi
                  fi; continue ;;
            RIGHT|LEFT) if [[ "$KEY" == RIGHT ]]; then rc=n; else rc=p; fi ;;
            OTHER) continue ;;
            $'\x7f'|$'\b') input="${input%?}"; continue ;;
            $'\x1b') if [[ -n "$input" ]]; then input=""; continue; fi; return 1 ;;
            "") rc=enter ;;
            *) rc="${KEY,,}"
               # Single letters are commands, everything after a first number is text.
               if [[ -n "$input" || "$rc" != [bqnp\ ] ]]; then input+="$KEY"; continue; fi ;;
        esac
        case "$rc" in
            b|q) return 1 ;;
            n) cur=-1; (( PAGER_PAGE + 1 >= pages )) || PAGER_PAGE=$((PAGER_PAGE + 1)); continue ;;
            p) cur=-1; (( PAGER_PAGE == 0 )) || PAGER_PAGE=$((PAGER_PAGE - 1)); continue ;;
            " ")
                [[ "$mode" == "many" ]] && (( cur >= 0 )) || continue
                row=${view[cur]}
                if [[ -n "${marked[$row]:-}" ]]; then unset "marked[$row]"; else marked[$row]=1; fi
                cur=$(( (cur + 1) % ${#view[@]} )); continue ;;
        esac

        # Enter
        if [[ "$input" == /* ]]; then
            filter="${input#/}"; input="" view=() cur=-1; PAGER_PAGE=0
            for i in "${!ROW_NAME[@]}"; do [[ "${ROW_NAME[i],,}" == *"${filter,,}"* ]] && view+=("$i"); done
            (( ${#view[@]} != 1 )) || cur=0
            continue
        fi
        if [[ -n "$input" ]]; then
            # "all" means all that are shown, not those that the search left out.
            if [[ "${input,,}" =~ ^\ *all\ *$ && "$mode" == "many" && ${#view[@]} -gt 0 ]]; then chosen=$(printf '%s\n' "${view[@]}")
            elif ! chosen=$(parse_selection "$input" "$total") || [[ -z "$chosen" ]] || [[ "$mode" == "one" && "$chosen" == *$'\n'* ]]; then
                message="Invalid selection. Use numbers from 1 to $total."; input=""; continue
            fi
        elif (( ${#marked[@]} == 0 )); then
            (( cur >= 0 )) || continue
            chosen="${view[cur]}"
        else chosen=""; fi
        while read -r i; do PICKED+=("${ROW_NAME[i]}"); done < <({ [[ -z "$chosen" ]] || echo "$chosen"; [[ ${#marked[@]} -eq 0 ]] || printf '%s\n' "${!marked[@]}"; } | sort -nu)
        return 0
    done
}

# Shows every name before anything is deleted, then asks.
delete_peers_confirmed() {
    local names=("$@") total=$# size i shown=0 done_=0 failed=0
    get_term_size; size=$((TERM_ROWS - 9))
    while (( shown < total )); do
        ui_draw_header_mini "Delete $total peer(s)"
        for (( i = shown; i < total && i < shown + size; i++ )); do printf "      %4d  %s\n" "$((i + 1))" "${names[$i]}"; done
        shown=$i
        if (( shown < total )); then
            printf "\n    ${T_DIM}$((total - shown)) more. Any key: next page, Q: cancel${T_RESET}"
            case "$(read_key_static)" in q|Q|$'\x1b') return 1 ;; esac
        fi
    done
    printf "\n"
    ui_confirm "Delete these $total peer(s) permanently? They lose access at once." || return 1
    if (( total > 5 )); then ui_confirm "Really delete all $total? This cannot be undone." || return 1; fi
    for i in "${names[@]}"; do
        if remove_peer_core "$i" true; then
            done_=$((done_ + 1)); printf "    ${T_GREEN}✓${T_RESET} Deleted: %s\n" "$i"
        else
            failed=$((failed + 1)); log_error "Not deleted: $i ($PEER_ERR)"
        fi
    done
    [[ $done_ -gt 0 ]] && log_success "Deleted $done_ peer(s)."
    [[ $failed -gt 0 ]] && log_error "$failed peer(s) could not be deleted."
    wait_key
    return 0
}

# Text on stdin, in less when it exists. LESS is cleared: -F would close short pages at once.
peer_show_text() {
    if command -v less &>/dev/null; then LESS="" less -R -K -P "Arrow keys to scroll, Q to close"; else cat; wait_key; fi
}

peer_show_qr() {
    local file="$CLIENT_DIR/$1.conf"
    if [[ ! -f "$file" ]]; then
        log_error "There is no client file for '$1'. Use 'Rotate Key' to create a new one."; wait_key; return 1
    fi
    if ! command -v qrencode &>/dev/null; then log_error "qrencode is not installed."; wait_key; return 1; fi
    qrencode -t UTF8 -r "$file" | peer_show_text
}

peer_show_config() {
    local file="$CLIENT_DIR/$1.conf"
    if [[ ! -f "$file" ]]; then
        log_error "There is no client file for '$1'. Use 'Rotate Key' to create a new one."; wait_key; return 1
    fi
    ui_clear
    peer_show_text < "$file"
}

# New clients need an address to dial. Ask once when it cannot be detected.
ask_endpoint_if_unknown() {
    [[ -n "$(get_endpoint_host)" ]] && return 0
    log_warn "The public address of this server could not be detected."
    local host; host=$(ui_prompt "Public IPv4 address or domain name")
    if [[ -z "$host" ]] || ! valid_endpoint_host "$host"; then log_error "Not a valid address. Nothing was created."; return 1; fi
    if valid_ipv4 "$host"; then db_set_config wan_ip "$host"; else db_set_config endpoint_hostname "$host"; fi
}

# ask_days: prints 1-365, or fails.
ask_days() {
    local days; days=$(ui_prompt "Days until it expires (1-365)" "7")
    if ! [[ "$days" =~ ^[0-9]{1,3}$ ]] || (( 10#$days < 1 || 10#$days > 365 )); then
        log_error "Enter a whole number from 1 to 365. Nothing was created."
        return 1
    fi
    echo "$((10#$days))"
}

# Add Temporary Peer Wizard (with expiry)
add_temp_peer_wizard() {
    ui_draw_header_mini "Add Temporary Peer"
    if ! wg_is_up; then
        log_error "WireGuard interface (wg0) is down. Start it first."
        wait_key
        return
    fi

    local name days expires
    name=$(ui_prompt "Peer name (e.g., guest-john)")
    [[ -z "$name" ]] && return
    if ! valid_peer_name "$name"; then
        log_error "Invalid name. Use letters, numbers, - and _ (max 32)."; wait_key; return
    fi
    if peer_exists "$name"; then
        log_error "Peer '$name' already exists. Remove it first or use another name."; wait_key; return
    fi
    days=$(ask_days) && ask_endpoint_if_unknown || { wait_key; return; }

    expires=$(( $(date +%s) + days * 86400 ))
    if ! peer_add_core "$name" "" "$expires"; then
        log_error "Peer was not created: $PEER_ERR"; wait_key; return
    fi
    log_success "Temporary peer '$name' created with IP $PEER_IP"
    printf "    ${T_YELLOW}It is deleted automatically after %s${T_RESET}\n\n" "$(date -d "@$expires" '+%Y-%m-%d %H:%M %Z')"
    cat "$CLIENT_DIR/$name.conf"
    ui_wait_key "Press any key to show the QR code..."
    peer_show_qr "$name"
}

# Add Bulk Peers Wizard
add_bulk_peers_wizard() {
    ui_draw_header_mini "Add Bulk Peers"
    if ! wg_is_up; then
        log_error "WireGuard interface (wg0) is down. Start it first."
        wait_key
        return
    fi
    printf "    ${T_DIM}One or more names, separated by commas (e.g., office, sina).${T_RESET}\n"
    printf "    ${T_DIM}With more than one peer per name they become office-1, office-2, ...${T_RESET}\n\n"

    local input count type expires=0 days item name n created=0 skipped=0 names=()
    local -a items
    input=$(ui_prompt "Name(s)")
    IFS=', ' read -ra items <<< "$input"
    [[ ${#items[@]} -eq 0 ]] && return

    count=$(ui_prompt "How many peers per name? (1-50)" "1")
    if ! [[ "$count" =~ ^[0-9]{1,2}$ ]] || (( 10#$count < 1 || 10#$count > 50 )); then
        log_error "Enter a whole number from 1 to 50. Nothing was created."; wait_key; return
    fi
    count=$((10#$count))
    for item in "${items[@]}"; do
        [[ -z "$item" ]] && continue
        for (( n = 1; n <= count; n++ )); do
            name="$item"; [[ $count -gt 1 ]] && name="$item-$n"
            if ! valid_peer_name "$name"; then
                log_error "Invalid name '$name'. Use letters, numbers, - and _ (max 32). Nothing was created."
                wait_key
                return
            fi
            names+=("$name")
        done
    done
    [[ ${#names[@]} -eq 0 ]] && return

    printf "\n    [1] Permanent (no expiry)\n    [2] Temporary (with expiry)\n\n"
    if ! type=$(pick_index 2); then log_info "Cancelled."; wait_key; return; fi
    if [[ "$type" == "1" ]]; then
        days=$(ask_days) || { wait_key; return; }
        expires=$(( $(date +%s) + days * 86400 ))
    fi
    ask_endpoint_if_unknown || { wait_key; return; }
    if ! ui_confirm "Create ${#names[@]} peer(s)?"; then log_info "Cancelled."; wait_key; return; fi

    for name in "${names[@]}"; do
        if peer_exists "$name"; then
            log_warn "Skipped '$name': it already exists."; skipped=$((skipped + 1)); continue
        fi
        if ! peer_add_core "$name" "" "$expires"; then
            log_error "Stopped at '$name': $PEER_ERR"; break
        fi
        created=$((created + 1))
        printf "    ${T_GREEN}✓${T_RESET} Created: %s (%s)\n" "$name" "$PEER_IP"
    done

    if [[ $created -gt 0 ]]; then
        log_success "Created $created of ${#names[@]} peer(s), $skipped skipped."
        [[ $expires -gt 0 ]] && log_info "They are deleted automatically after $(date -d "@$expires" '+%Y-%m-%d %H:%M %Z')."
        printf "    ${T_DIM}Client files: %s/${T_RESET}\n" "$CLIENT_DIR"
    else
        log_warn "No peer was created."
    fi
    wait_key
}

# Bulk Remove Peers Wizard
remove_bulk_peers_wizard() {
    PAGER_PAGE=0
    load_peer_rows
    peer_pager many "Bulk Remove Peers" "$(printf '%-16s %s' IP STATUS)" || return
    delete_peers_confirmed "${PICKED[@]}"
}

# View Usage Screen - usage per peer as a table or as bars, refreshed every 2 s
view_usage_screen() {
    local view="table" page=0 rows=() row pages size key rest rc i width frame
    local name bytes used lim left st color bar max active deleted
    while true; do
        usage_collect
        rows=(); while IFS= read -r row; do [[ -n "$row" ]] && rows+=("$row"); done < <(
            if [[ "$view" == "table" ]]; then usage_table; else usage_table | sort -t'|' -k2,2nr -k1,1; fi)
        active=$(printf '%s\n' "${rows[@]}" | awk -F'|' '{ s += $2; if ($2 > m) m = $2 } END { printf "%.0f %.0f", s, m }')
        max="${active#* }"; active="${active% *}"
        deleted=$(db_query "SELECT COALESCE(SUM(rx_bytes+tx_bytes),0) FROM historical_usage;")

        get_term_size
        size=$((TERM_ROWS - 12)); pages=$(( (${#rows[@]} + size - 1) / size )); [[ $pages -lt 1 ]] && pages=1
        [[ $page -ge $pages ]] && page=$((pages - 1))
        width=$((TERM_COLS - 50)); [[ $width -gt 60 ]] && width=60
        frame=$(
            ui_draw_header_mini "Usage per Peer (page $((page + 1)) of $pages)"
            wg_is_up || log_warn "WireGuard is not running. These are the last saved numbers."
            if [[ "$view" == "table" ]]; then
                printf "    ${T_WHITE}%-32s %8s %8s %8s  %s${T_RESET}\n" "PEER" "USED" "LIMIT" "LEFT" "STATUS"
            else
                printf "    ${T_WHITE}%-32s %8s${T_RESET}\n" "PEER (most used first)" "USED"
            fi
            for (( i = page * size; i < ${#rows[@]} && i < (page + 1) * size; i++ )); do
                IFS='|' read -r name bytes used lim left st <<< "${rows[$i]}"
                if [[ "$view" == "graph" ]]; then
                    bar=$(awk -v b="$bytes" -v m="$max" -v w="$width" 'BEGIN { n = m > 0 ? int(b * w / m + 0.5) : 0; if (b > 0 && n < 1) n = 1; while (n-- > 0) printf "█" }')
                    printf "    %-32.32s %8s ${T_CYAN}%s${T_RESET}\n" "$name" "$used" "$bar"
                    continue
                fi
                color="$T_GREEN"
                case "$st" in "OVER LIMIT"|DISABLED) color="$T_RED" ;; [89][0-9]%) color="$T_YELLOW" ;; esac
                printf "    %-32.32s %8s %8s %8s  ${color}%s${T_RESET}\n" "$name" "$used" "$lim" "$left" "$st"
            done
            [[ ${#rows[@]} -eq 0 ]] && log_info "No peers yet."
            printf "\n    ${T_WHITE}Current peers: %s   Deleted peers (last 90 days): %s${T_RESET}\n" "$(fmt_bytes "$active")" "$(fmt_bytes "$deleted")"
            printf "\n    ${T_DIM}[G] %s  [H] Deleted peers  [N] Next  [P] Previous  [B] Back${T_RESET}" \
                "$([[ "$view" == "table" ]] && echo Graph || echo Table)"
        )
        printf '%s' "$frame"

        key=""; read -rsn1 -t 2 key; rc=$?
        [[ $rc -ne 0 && $rc -le 128 ]] && return   # end of input; a timeout is above 128
        if [[ "$key" == $'\x1b' ]]; then
            rest=""; read -rsn2 -t 0.05 rest
            case "$rest" in "") return ;; "[A"|"[D") key=p ;; "[B"|"[C") key=n ;; esac
        fi
        case "$key" in
            g|G) page=0; if [[ "$view" == "table" ]]; then view="graph"; else view="table"; fi ;;
            h|H) show_historical_usage_deleted_peers ;;
            n|N) page=$((page + 1)) ;;
            p|P) if [[ $page -gt 0 ]]; then page=$((page - 1)); fi ;;
            b|B|q|Q) return ;;
        esac
    done
}

# Usage of deleted peers. check_limits drops entries after 90 days.
show_historical_usage_deleted_peers() {
    local page=0 rows=() row size pages i name rx tx at input
    while true; do
        rows=(); while IFS= read -r row; do [[ -n "$row" ]] && rows+=("$row"); done < <(
            db_query "SELECT peer_name, COALESCE(rx_bytes,0), COALESCE(tx_bytes,0), datetime(deleted_at,'localtime') FROM historical_usage ORDER BY deleted_at DESC, id DESC;" |
            awk -F'|' "$AWK_SIZE"' { print $1 "|" size($2) "|" size($3) "|" $4 }')
        get_term_size
        size=$((TERM_ROWS - 11)); pages=$(( (${#rows[@]} + size - 1) / size )); [[ $pages -lt 1 ]] && pages=1
        [[ $page -ge $pages ]] && page=$((pages - 1))
        ui_draw_header_mini "Usage of Deleted Peers (page $((page + 1)) of $pages)"
        printf "    ${T_DIM}Kept for 90 days. Sent and received as seen by the client.${T_RESET}\n"
        printf "    ${T_WHITE}%-32s %10s %10s  %s${T_RESET}\n" "PEER" "SENT" "RECEIVED" "DELETED"
        for (( i = page * size; i < ${#rows[@]} && i < (page + 1) * size; i++ )); do
            IFS='|' read -r name rx tx at <<< "${rows[$i]}"
            printf "    %-32s %10s %10s  %s\n" "$name" "$rx" "$tx" "$at"
        done
        [[ ${#rows[@]} -eq 0 ]] && log_info "No deleted peers."
        printf "\n    ${T_DIM}[N] Next  [P] Previous  [C] Clear list  [B] Back${T_RESET}\n"
        input=$(ui_prompt "Action")
        case "${input,,}" in
            ""|b|q) return ;;
            n) page=$((page + 1)) ;;
            p) if [[ $page -gt 0 ]]; then page=$((page - 1)); fi ;;
            c)
                if ui_confirm "Delete the usage records of all deleted peers?"; then
                    if db_exec "DELETE FROM historical_usage;"; then log_success "List cleared."; else log_error "The database is busy. Nothing was cleared."; fi
                    sleep 1
                fi ;;
        esac
    done
}

# Data limit: set, remove, or start counting from zero again
# Uses the variables of data_limit_screen.
draw_data_limit() {
    ui_draw_header_mini "Data Limit: $name"
    printf "    Used: %s   Limit: %s   Status: %s\n" "$used" "$lim" "$st"
    printf "    ${T_DIM}The limit counts sent and received data, in total or per month.${T_RESET}\n\n"
    menu_option "1" "Set limit" ""
    menu_option "2" "Remove limit" ""
    menu_option "3" "Reset usage to zero" "A new month does this by itself for monthly limits"
    printf "\n"
    menu_option "B" "Back" ""
    ui_menu_footer
}

# data_limit_screen NAME
data_limit_screen() {
    local name="$1" bytes used lim left st text gb before after
    IFS='|' read -r _ bytes used lim left st < <(usage_table | awk -F'|' -v n="$name" '$1 == n')
    ui_menu draw_data_limit -
    [[ "$KEY" == [123] ]] || return
    before=$(db_query "SELECT COALESCE(disabled,0) FROM peers WHERE name='$(sanitize_input "$name")';")
    case "$KEY" in
        1)
            gb=$(ui_prompt "Limit in GB (1-999999)")
            [[ -z "$gb" ]] && return
            if ! [[ "$gb" =~ ^[0-9]{1,6}$ ]] || (( 10#$gb < 1 )); then
                log_error "Enter a whole number from 1 to 999999. Nothing was changed."; wait_key; return
            fi
            text=$(ui_prompt "Count [t] in total or [m] per month, from the 1st (Enter = no change)")
            case "${text,,}" in t|total) text=total ;; m|month|monthly) text=monthly ;; "") ;;
                *) log_error "Answer t or m. Nothing was changed."; wait_key; return ;; esac
            if ! peer_set_limit "$name" "$gb" "$text"; then log_error "Limit was not saved: $PEER_ERR"; wait_key; return; fi
            log_success "Limit for '$name' is now $((10#$gb))GB."
            (( ${bytes:-0} >= 10#$gb * 1073741824 )) && check_limits ;;
        2)
            if ! peer_set_limit "$name" 0; then log_error "Limit was not removed: $PEER_ERR"; wait_key; return; fi
            log_success "'$name' has no limit now." ;;
        3)
            ui_confirm "Set the usage of '$name' ($used) to zero?" || return
            if ! peer_usage_reset "$name"; then log_error "Usage was not reset: $PEER_ERR"; wait_key; return; fi
            log_success "Usage of '$name' starts from zero." ;;
    esac
    after=$(db_query "SELECT COALESCE(disabled,0) FROM peers WHERE name='$(sanitize_input "$name")';")
    if [[ "$before" == "1" && "$after" == "0" ]]; then
        log_success "'$name' was blocked by its limit and can connect again."
    elif [[ "$before" == "1" ]]; then
        log_info "'$name' is still disabled. Use Enable/Disable to turn it on."
    fi
    wait_key
}

set_data_limit_wizard() {
    PAGER_PAGE=0
    while true; do
        usage_collect
        local name bytes used lim left st text
        ROW_NAME=() ROW_TEXT=()
        while IFS='|' read -r name bytes used lim left st; do
            [[ -n "$name" ]] || continue
            printf -v text '%10s %10s  %s' "$used" "$lim" "$st"
            ROW_NAME+=("$name"); ROW_TEXT+=("$text")
        done < <(usage_table)
        peer_pager one "Data Limits" "$(printf '%10s %10s  %s' USED LIMIT STATUS)" || return
        data_limit_screen "${PICKED[0]}"
    done
}

# Peer list with a page per peer
list_peers_screen() {
    reconcile_db_with_files &>/dev/null
    PAGER_PAGE=0
    while true; do
        load_peer_rows
        peer_pager one "Peers" "$(printf '%-16s %s' IP STATUS)" || return
        peer_actions_screen "${PICKED[0]}"
    done
}

# Uses $name of peer_actions_screen.
draw_peer_actions() {
    local n id pub ip rx tx limit expires created reason disabled hs st period routes color
    n=$(sanitize_input "$name")
    ui_draw_header_mini "Peer: $name"
    IFS='|' read -r id pub ip rx tx limit expires created disabled reason period routes < <(db_query "SELECT id, public_key, allowed_ips, COALESCE(total_rx_bytes,0), COALESCE(total_tx_bytes,0), COALESCE(data_limit_gb,0), CASE WHEN typeof(expires_at)='integer' THEN expires_at ELSE '' END, datetime(created_at,'localtime'), COALESCE(disabled,0), COALESCE(disabled_reason,''), COALESCE(limit_period,''), COALESCE(client_routes,'') FROM peers WHERE name='$n';")
    if [[ -z "$id" ]]; then
        log_warn "'$name' is not in the database (only a client file exists, or it was just deleted)."
    else
        hs=$(wg show wg0 latest-handshakes 2>/dev/null | awk -v k="$pub" '$1 == k { print $2 }')
        color="$T_GREEN"; st="Enabled"
        if [[ "$disabled" == "1" ]]; then
            color="$T_YELLOW"; st="Disabled"
            [[ "$reason" == "limit" ]] && { color="$T_RED"; st="Disabled (data limit reached)"; }
        elif [[ $(( $(date +%s) - ${hs:-0} )) -lt 180 ]]; then st="Enabled, online now"; fi
        if [[ "${hs:-0}" -gt 0 ]]; then hs=$(date -d "@$hs" '+%Y-%m-%d %H:%M %Z'); else hs="none since WireGuard started"; fi
        printf "    ${T_CYAN}%-16s${T_RESET} %s\n" "Status:" "$color● $st$T_RESET" "IP address:" "${ip%%/*}" "Public key:" "$pub" "Last handshake:" "$hs" \
            "Used:" "$(fmt_bytes $((rx + tx))) (sent $(fmt_bytes "$rx"), received $(fmt_bytes "$tx"))"
        if [[ "$limit" -gt 0 ]]; then
            st=$(( (rx + tx) * 100 / (limit * 1073741824) ))
            printf "    ${T_CYAN}%-16s${T_RESET} %s  %s\n" "Data limit:" "${limit}GB$([[ "$period" == monthly ]] && echo " per month")" "$(ui_bar "$st" 20) $st%"
        else printf "    ${T_CYAN}%-16s${T_RESET} %s\n" "Data limit:" "none"; fi
        printf "    ${T_CYAN}%-16s${T_RESET} %s\n" "VPN traffic:" "$([[ -n "$routes" ]] && client_routes "$routes" || echo "everything")" \
            "Expires:" "$([[ -n "$expires" ]] && date -d "@$expires" '+%Y-%m-%d %H:%M %Z' || echo never)" "Created:" "$created"
    fi
    printf "\n"
    menu_option "1" "Show QR code" "Scan it with the WireGuard app"
    menu_option "2" "Show config" "Contains the private key"
    menu_option "3" "Change expiry" ""
    menu_option "4" "VPN traffic" "Everything, or only some networks"
    menu_option "5" "Data limit" ""
    menu_option "6" "$([[ "$disabled" == "1" ]] && echo Enable || echo Disable)" ""
    menu_option "7" "Rename" ""
    menu_option "8" "Rotate keys" "For a lost or stolen device"
    menu_option "9" "Delete" ""
    printf "\n"
    menu_option "B" "Back" ""
    ui_menu_footer
}

peer_actions_screen() {
    local name="$1"
    while true; do
        ui_menu draw_peer_actions
        case "$KEY" in
            1) peer_show_qr "$name" ;;
            2) peer_show_config "$name" ;;
            3) peer_expiry_wizard "$name" ;;
            4) peer_routes_wizard "$name" ;;
            5) usage_collect; data_limit_screen "$name" ;;
            6) toggle_peer_status_wizard "$name" ;;
            7) rename_peer_wizard "$name"; name="${PICKED_NAME:-$name}" ;;
            8) rotate_peer_keys_wizard "$name" ;;
            9) delete_peers_confirmed "$name"; peer_exists "$name" || return ;;
            b|B|q|Q|$'\x1b') unset "UI_MARK[draw_peer_actions]"; return ;;
        esac
    done
}

peer_expiry_wizard() {
    local v at
    printf "\n    ${T_DIM}The peer is deleted when it expires. Examples: 30 (days from now), 2027-05-31, 0 (never)${T_RESET}\n\n"
    v=$(ui_prompt "Expires")
    [[ -n "$v" ]] || return
    if [[ "$v" =~ ^[0-9]{1,4}$ ]]; then at=$(cli_expiry "$v")
    elif [[ "$v" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] && at=$(date -d "$v 23:59:59" +%s 2>/dev/null); then :
    else log_error "Enter a number of days or a date like 2027-05-31. Nothing was changed."; wait_key; return; fi
    if peer_set_expiry "$1" "$at"; then log_success "Saved."; else log_error "Not changed: $PEER_ERR"; fi
    wait_key
}

peer_routes_wizard() {
    local v routes
    printf "\n    ${T_DIM}What this device sends through the VPN:${T_RESET}\n"
    printf "      %-22s %s\n" all "everything (default)" vpn "only traffic to the VPN network, normal internet stays direct" \
        "vpn,192.168.1.0/24" "the VPN and the networks you name"
    printf "\n"
    v=$(ui_prompt "Networks (Enter = no change)")
    [[ -n "$v" ]] || return
    routes="$v"; [[ "${v,,}" != all ]] || routes=""
    if peer_set_routes "$1" "$routes"; then
        log_success "Saved. The device needs the new config: scan the QR code again."
    else
        log_error "Not changed: $PEER_ERR"
    fi
    wait_key
}

# Remove expired peers. Runs from cron, so it also works without the API.
check_expiry() {
    [[ -f "$DB_PATH" ]] || return 0
    local peer
    while IFS= read -r peer; do
        [[ -n "$peer" ]] || continue
        remove_peer_core "$peer" "true" && log_info "Peer '$peer' has expired and was removed."
    done < <(db_query "SELECT name FROM peers WHERE typeof(expires_at)='integer' AND expires_at > 0 AND expires_at <= $(date +%s);")
}

# Disable peers that used up their data limit.
check_limits() {
    [[ -f "$DB_PATH" ]] || return 0
    local peer
    usage_collect
    with_lock _start_months
    while IFS= read -r peer; do
        [[ -n "$peer" ]] || continue
        peer_set_enabled "$peer" 0 limit && log_warn "Peer '$peer' used up its data limit and was disabled."
    done < <(db_query "SELECT name FROM peers WHERE COALESCE(disabled,0)=0 AND data_limit_gb > 0 AND COALESCE(total_rx_bytes,0)+COALESCE(total_tx_bytes,0) >= data_limit_gb*1073741824;")
    db_exec "DELETE FROM historical_usage WHERE deleted_at < date('now', '-90 days');"
}

# Delete every peer whose name matches a regular expression
remove_peers_regex_wizard() {
    ui_draw_header_mini "Delete by Name Pattern"
    printf "    The pattern is a regular expression, not a wildcard.\n"
    printf "    It matches anywhere in the name unless you use ^ (start) and \$ (end).\n\n"
    printf "      %-18s %s\n" '^test-' 'names that start with "test-"' '-old$' 'names that end with "-old"' \
        '^user-[0-9]+$' 'user-1, user-25, ... but not user-x' 'guest' 'names with "guest" anywhere'
    printf "\n    ${T_DIM}\"*\" repeats the character before it: use \".*\" for \"anything\".${T_RESET}\n\n"

    local regex rc n matches=()
    regex=$(ui_prompt "Pattern")
    [[ -z "$regex" ]] && return
    [[ "" =~ $regex ]]; rc=$?
    if [[ $rc -eq 2 ]]; then
        log_error "'$regex' is not a valid regular expression. Nothing was deleted."; wait_key; return
    fi
    while IFS='|' read -r n _; do
        [[ -n "$n" && "$n" =~ $regex ]] && matches+=("$n")
    done < <(scan_peers)
    if [[ ${#matches[@]} -eq 0 ]]; then
        log_warn "No peer name matches '$regex'."; wait_key; return
    fi
    delete_peers_confirmed "${matches[@]}"
}

# Remove Peer Main Menu
remove_peer_wizard() {
    local choice
    while true; do
        ui_draw_header_mini "Remove Peer"
        printf "    [1] Select from list\n    [2] Delete by name pattern (regular expression)\n    [B] Back\n\n"
        choice=$(ui_prompt "Option")
        case "${choice,,}" in
            1) remove_peer_selector_wizard ;;
            2) remove_peers_regex_wizard ;;
            ""|b|q) return ;;
            *) log_error "Choose 1, 2 or B."; sleep 1 ;;
        esac
    done
}

# Remove one peer chosen from the list
remove_peer_selector_wizard() {
    PAGER_PAGE=0
    load_peer_rows
    peer_pager one "Remove Peer" "$(printf '%-16s %s' IP STATUS)" || return
    delete_peers_confirmed "${PICKED[0]}"
}

show_qr_wizard() {
    reconcile_db_with_files &>/dev/null
    PAGER_PAGE=0
    while true; do
        load_peer_rows
        peer_pager one "Show QR Code" "$(printf '%-16s %s' IP STATUS)" || return
        peer_show_qr "${PICKED[0]}"
    done
}


# Security Screen
draw_security() {
    ui_draw_header_mini "Security & Access"

    menu_option "1" "Firewall Ports" "Open or close ports, change mode"
    menu_option "2" "Firewall Status" "Active nftables rules"
    menu_option "3" "Audit Log" "Who changed what"
    printf "\n"
    menu_option "B" "Back" ""
    ui_menu_footer
}

screen_security() {
    while true; do
        ui_menu draw_security
        case "$KEY" in
            1) screen_firewall_ports ;;
            2) show_firewall_status ;;
            3) view_audit ;;
            q|Q) cleanup_exit 0 ;;
            b|B|$'\x1b') return ;;
        esac
    done
}

# ─── Firewall Port Management Screen ─────────────────────────────────────────

draw_firewall_ports() {
    ui_draw_header_mini "Firewall Port Manager"
    case "$firewall_mode" in
        samnet)
            printf "    ${T_GREEN}●${T_RESET} Mode: ${T_BOLD}SamNet Managed${T_RESET}\n"
            printf "    ${T_DIM}Everything that is not in this list is closed.${T_RESET}\n\n"
            if nft list table inet samnet-ports &>/dev/null; then
                fw_open_ports | awk -F'|' -v c="$T_CYAN" -v d="$T_DIM" -v r="$T_RESET" '
                    { lock = ($3 ~ /^(wireguard-vpn|sshd-port|web-ui)$/) ? d "always open" r : ""
                      printf "    %s%2d.%s %-13s %-5s %-24s %s\n", c, NR, r, $1, $2, $3, lock }'
            else
                log_warn "The port rules are not loaded, so all ports are open. Choose [L] to load them." 2>&1
            fi
            printf "\n    ${T_DIM}Ports that Docker containers publish do not pass this list.${T_RESET}\n\n"
            menu_option "A" "Add Port" "Open a new port"
            menu_option "R" "Remove Port" "Close a port"
            menu_option "P" "Presets" "Quick port templates"
            menu_option "L" "Reload" "Load the rules again"
            ;;
        external)
            printf "    ${T_YELLOW}●${T_RESET} Mode: ${T_BOLD}External Firewall${T_RESET} ${T_DIM}(%s)${T_RESET}\n" "$(fw_detect_external | grep . || echo "none found")"
            printf "    ${T_DIM}Open and close ports with that firewall. SamNet only does the VPN routing.${T_RESET}\n\n"
            if ufw status 2>/dev/null | grep -q "^Status: active"; then ufw status | sed 's/^/    /'; printf "\n"
            elif firewall-cmd --state &>/dev/null; then firewall-cmd --list-all | sed 's/^/    /'; printf "\n"; fi
            ;;
        none)
            printf "    ${T_RED}●${T_RESET} Mode: ${T_BOLD}No Firewall${T_RESET}\n"
            printf "    ${T_DIM}SamNet blocks nothing. Every program on this server can be reached.${T_RESET}\n\n"
            ;;
    esac

    menu_option "V" "View Rules" "Open ports and listening programs"
    menu_option "M" "Change Mode" "Switch firewall mode"
    menu_option "B" "Back" ""
    ui_menu_footer
}

screen_firewall_ports() {
    local firewall_mode
    while true; do
        firewall_mode=$(get_firewall_mode)
        ui_menu draw_firewall_ports
        case "$KEY" in
            v|V) show_firewall_rules_table ;;
            m|M) run_firewall_mode_wizard ;;
            b|B|$'\x1b') return ;;
            a|A) [[ "$firewall_mode" == "samnet" ]] && firewall_add_port_wizard ;;
            r|R) [[ "$firewall_mode" == "samnet" ]] && firewall_remove_port_wizard ;;
            p|P) [[ "$firewall_mode" == "samnet" ]] && firewall_presets_menu ;;
            l|L) [[ "$firewall_mode" == "samnet" ]] && { printf "\n"; apply_firewall; wait_key; } ;;
        esac
    done
}

# PORT|PROTO|NAME for every port rule in the loaded table.
fw_open_ports() {
    nft list chain inet samnet-ports input 2>/dev/null |
        sed -nE '/sport 67|udp dport 546 /d; s/^.*(tcp|udp) dport (\{[^}]*\}|[^ ]+)(.*) accept( comment "([^"]*)")?.*$/\2|\1|\5/p' |
        sed 's/|user: /|/; s/|$/|own rule/'
}

firewall_add_port_wizard() {
    local port proto label
    ui_draw_header_mini "Add Firewall Port"
    port=$(ui_prompt "Port number (1-65535)")
    [[ -z "$port" ]] && return
    if ! valid_port "$port"; then log_error "Invalid port number"; wait_key; return; fi
    proto=$(ui_prompt "Protocol (tcp or udp)" "tcp"); proto="${proto,,}"
    if [[ "$proto" != "tcp" && "$proto" != "udp" ]]; then log_error "Enter tcp or udp"; wait_key; return; fi
    label=$(ui_prompt "Label" "user-defined")
    printf "\n"
    if ui_confirm "Open port $port/$proto to everybody?"; then add_firewall_port "$port" "$proto" "$label"; else log_info "Cancelled"; fi
    wait_key
}

firewall_remove_port_wizard() {
    local port proto
    ui_draw_header_mini "Remove Firewall Port"
    port=$(ui_prompt "Port number to close")
    [[ -z "$port" ]] && return
    proto=$(ui_prompt "Protocol (tcp or udp)" "tcp")
    remove_firewall_port "$port" "${proto,,}"
    wait_key
}

draw_firewall_presets() {
    ui_draw_header_mini "Firewall Presets"
    printf "    A preset replaces your own port rules.\n"
    printf "    SSH, VPN and Web UI ports always stay open.\n\n"
    menu_option "1" "Minimal" "No other ports"
    menu_option "2" "Web Server" "80, 443"
    menu_option "3" "Web + Honeypot" "80, 443, 2222"
    menu_option "4" "Development" "3000, 8080"
    printf "\n"
    menu_option "B" "Back" ""
    ui_menu_footer
}

firewall_presets_menu() {
    ui_menu draw_firewall_presets -
    case "$KEY" in
        1) apply_firewall_preset "minimal" ;;
        2) apply_firewall_preset "webserver" ;;
        3) apply_firewall_preset "webhoneypot" ;;
        4) apply_firewall_preset "development" ;;
    esac
}

apply_firewall_preset() {
    local rules="" spec closed port proto prog
    case "$1" in
        minimal) ;;
        webserver) spec="80:http 443:https" ;;
        webhoneypot) spec="80:http 443:https 2222:honeypot" ;;
        development) spec="3000:dev-server 8080:alt-http" ;;
        *) log_error "Unknown preset: $1"; return 1 ;;
    esac
    fw_require_samnet_mode || { wait_key; return 1; }
    # shellcheck disable=SC2086
    for port in ${spec:-}; do rules+="tcp dport ${port%:*} accept comment \"${port#*:}\""$'\n'; done
    
    closed=$(fw_user_rules | sed 's/ comment ".*//' | grep -vxF -f <(sed 's/ comment ".*//' <<< "$rules" | grep . || echo "-"))
    if [[ -n "$closed" ]]; then
        printf "\n  These rules of yours will be removed:\n"
        sed 's/^/    - /' <<< "$closed"
        while read -r port proto prog; do
            [[ -n "$port" ]] && grep -qE "^$proto dport $port accept" <<< "$closed" && log_warn "$prog listens on $port/$proto and can no longer be reached from outside."
        done < <(fw_listeners)
    fi
    printf "\n"
    if ! ui_confirm "Apply this preset?"; then log_info "Cancelled. Nothing was changed."; wait_key; return; fi
    if fw_ports_commit <<< "$rules"; then log_success "Preset applied. SSH stays open on: $(fw_ssh_ports | tr '\n' ' ')"; fi
    wait_key
}

# Uses $detected and $current of run_firewall_mode_wizard.
draw_firewall_mode() {
    ui_draw_header_mini "Firewall Mode"
    [[ -z "$detected" ]] || printf "    ${T_YELLOW}This server already uses a firewall: %s. Recommended: 2${T_RESET}\n\n" "$detected"
    printf "    Current choice: ${T_BOLD}%s${T_RESET}\n\n" "$current"
    menu_option "1" "SamNet Managed" "Only the ports you allow here are open"
    menu_option "2" "External Firewall" "UFW, firewalld or your own rules decide"
    menu_option "3" "No Firewall" "SamNet blocks nothing"
    menu_option "B" "Back" "Keep the current choice"
    printf "\n    ${T_DIM}VPN routing works in every mode.${T_RESET}\n"
    ui_menu_footer
}

# run_firewall_mode_wizard [install]
# During an install it only stores the choice in W_FW/W_KEEP. Otherwise it saves and
# applies the new mode. Returns 1 for "back".
run_firewall_mode_wizard() {
    local install_mode="${1:-}" current detected key new keep=yes list
    detected=$(fw_detect_external)
    if [[ "$install_mode" == "install" ]]; then current="$W_FW"; else current=$(get_firewall_mode); fi
    
    while true; do
        ui_menu draw_firewall_mode -
        case "$KEY" in
            1) new=samnet; break ;;
            2) new=external; break ;;
            3) new=none; break ;;
            b|B|$'\x1b') return 1 ;;
        esac
    done
    printf "\n"
    
    if [[ "$new" == "samnet" ]]; then
        [[ -z "$detected" ]] || log_warn "$detected stays active too. A port must then be open in both."
        printf "    SSH stays open: port %s\n" "$(fw_ssh_ports | tr '\n' ' ')"
        list=""
        if [[ "$current" != "samnet" || ! -s "$FW_PORTS_FILE" ]]; then list=$(fw_listeners); fi
        if [[ -n "$list" ]]; then
            printf "\n    Other programs that can be reached on this server now:\n\n"
            awk '{ printf "      %-6s %-4s %s\n", $1, $2, $3 }' <<< "$list"
            printf "\n    Keep these ports open? With 'n' they are closed. [Y/n] "
            key=$(read_key_static); printf "%s\n" "$key"
            if [[ "${key,,}" == "n" ]]; then keep=no; fi
        fi
    elif [[ "$new" == "none" ]]; then
        ui_confirm "Every program on this server can then be reached. Continue?" || return 1
    fi
    
    if [[ "$install_mode" == "install" ]]; then W_FW="$new"; W_KEEP="$keep"; return 0; fi
    if [[ ! -f "$WG_CONF" ]]; then
        log_error "SamNet-WG is not installed yet. Run the installer first."
        wait_key; return 1
    fi
    if ui_confirm "Change the firewall mode to '$new' now?"; then
        db_set_config firewall_mode "$new"
        FW_KEEP_PORTS="$keep"
        if ! apply_firewall; then
            FW_KEEP_PORTS=yes
            db_set_config firewall_mode "$current"
            log_error "The mode was not changed. Going back to '$current'."
            apply_firewall >/dev/null
        fi
        FW_KEEP_PORTS=yes
    else log_info "Cancelled. Nothing was changed."; fi
    wait_key
    return 0
}

# ─── Open ports and listening programs ───────────────────────────────────────

show_firewall_rules_table() {
    fw_pager "Open Ports" "$(
        printf "  ${T_BOLD}Firewall mode: %s${T_RESET}\n" "$(get_firewall_mode)"
        if nft list table inet samnet-ports &>/dev/null; then
            printf "\n  ${T_CYAN}%-20s %-7s %s${T_RESET}\n" "OPEN PORT" "PROTO" "NAME"
            fw_open_ports | awk -F'|' '{ printf "  %-20s %-7s %s\n", $1, $2, $3 }'
        fi
        if ufw status 2>/dev/null | grep -q "^Status: active"; then
            printf "\n  ${T_CYAN}UFW${T_RESET}\n"; ufw status | sed '1d;/^$/d;s/^/  /'
        fi
        if firewall-cmd --state &>/dev/null; then
            printf "\n  ${T_CYAN}FIREWALLD${T_RESET}\n"; firewall-cmd --list-all | sed 's/^/  /'
        fi
        printf "\n  ${T_CYAN}%-20s %-7s %s${T_RESET}\n" "PORT IN USE" "PROTO" "PROGRAM"
        ss -Hlntup 2>/dev/null | awk '{ prog = "-"; if (match($0, /"[^"]+"/)) prog = substr($0, RSTART + 1, RLENGTH - 2)
            line = sprintf("  %-20s %-7s %s", $5, $1, prog); if (!seen[line]++) print line }'
    )"
}

show_firewall_status() {
    fw_pager "Active nftables Rules" "$(nft list ruleset 2>&1 | sed 's/^/  /')"
}

# fw_pager TITLE TEXT: short text waits for a key, long text can be scrolled.
fw_pager() {
    ui_draw_header_mini "$1"
    if (( $(wc -l <<< "$2") > ${TERM_ROWS:-24} - 8 )) && command -v less &>/dev/null; then
        less -R -P "Arrows or PgUp/PgDn to scroll, q to go back" <<< "$2"
    else
        printf '%s\n' "$2"
        wait_key
    fi
}

# Show Logs Screen
show_logs_screen() {
    ui_draw_header_mini "System Logs"
    printf "    ${T_CYAN}${T_BOLD}WireGuard:${T_RESET}\n"
    journalctl -u wg-quick@wg0 --no-pager -n 10 2>/dev/null | sed 's/^/    /'
    printf "\n    ${T_CYAN}${T_BOLD}API:${T_RESET}\n"
    if docker inspect samnet-wg-api &>/dev/null; then
        docker logs --tail 20 samnet-wg-api 2>&1 | cut -c "1-$((TERM_COLS - 6))" | sed 's/^/    /'
    else
        printf "    ${T_DIM}The API container is not deployed.${T_RESET}\n"
    fi
    wait_key
}

# Live transfer per peer
show_traffic_stats() {
    local interval key rows
    while true; do
        get_term_size
        ui_draw_header_mini "Traffic Statistics (Live)"
        printf "    ${T_DIM}Counted since WireGuard started. Totals per peer: Peer Management > View Usage.${T_RESET}\n\n"
        
        if ! wg_is_up; then
            printf "    ${T_YELLOW}WireGuard is not running.${T_RESET}\n"
            interval=5
        else
            rows=$((TERM_ROWS - 14)); [[ $rows -lt 5 ]] && rows=5
            # Names come from the database; peers added by hand show the start of their key.
            {
                db_query "SELECT 'N', public_key, name FROM peers;" 2>/dev/null
                wg show wg0 dump 2>/dev/null | awk -F'\t' 'NR > 1 { print "P|" $1 "|" $5 "|" $6 "|" $7 }'
            } | awk -F'|' -v now="$(date +%s)" -v rows="$rows" -v ok="$T_GREEN" -v dim="$T_DIM" -v off="$T_RESET" '
                function size(b,   u) { u = 1; while (b >= 1024 && u < 5) { b /= 1024; u++ } return sprintf(u == 1 ? "%d %s" : "%.1f %s", b, substr("B  KiBMiBGiBTiB", u * 3 - 2, 3)) }
                function ago(t,   d) {
                    if (t == 0) return "never"
                    d = now - t
                    return d < 60 ? d "s ago" : d < 3600 ? int(d / 60) "m ago" : d < 86400 ? int(d / 3600) "h ago" : int(d / 86400) "d ago"
                }
                $1 == "N" { name[$2] = $3 }
                $1 == "P" {
                    n++; rx += $4; tx += $5
                    nm[n] = ($2 in name) ? name[$2] : substr($2, 1, 10) "..."
                    r[n] = $4; t[n] = $5; h[n] = $3
                }
                END {
                    printf "    %-32s %12s %12s %12s\n", "PEER", "RECEIVED", "SENT", "HANDSHAKE"
                    # Busiest first, as many as fit on the screen
                    for (k = 1; k <= n && k <= rows; k++) {
                        best = 0
                        for (i = 1; i <= n; i++) if (!(i in done) && (!best || r[i] + t[i] > r[best] + t[best])) best = i
                        done[best] = 1
                        printf "    %-32s %12s %12s %12s\n", nm[best], size(r[best]), size(t[best]), ago(h[best])
                    }
                    if (n > rows) printf "    %s... and %d more%s\n", dim, n - rows, off
                    printf "\n    %s%-32s %12s %12s%s\n", ok, "TOTAL (" n + 0 " peers)", size(rx), size(tx), off
                }'
            interval=5
        fi
        
        printf "\n    ${T_DIM}Refreshes every ${interval}s. [B] Back${T_RESET}\n"
        if read -rsn1 -t "$interval" key; then
            case "$key" in b|B|q|Q|$'\x1b') return ;; esac
        elif [[ $? -le 128 ]]; then
            return   # end of input, not a timeout
        fi
    done
}

# Observability Screen
draw_observability() {
    ui_draw_header_mini "Observability"

    menu_option "1" "Live Status" "Watch mode"
    menu_option "2" "Traffic Stats" "Live transfer per peer"
    menu_option "3" "Health Check" "VPN, firewall, API"
    menu_option "4" "Logs" "WireGuard and API"
    printf "\n"
    menu_option "B" "Back" ""
    ui_menu_footer
}

screen_observability() {
    while true; do
        ui_menu draw_observability
        case "$KEY" in
            1) run_watch_mode ;;
            2) show_traffic_stats ;;
            3) check_health ;;
            4) show_logs_screen ;;
            q|Q) cleanup_exit 0 ;;
            b|B|$'\x1b') return ;;
        esac
    done
}

# Health Check
# health_line ok|warn|fail TEXT
health_line() {
    case "$1" in
        ok)   printf "    ${T_GREEN}✓${T_RESET} %s\n" "$2" ;;
        warn) printf "    ${T_YELLOW}⚠${T_RESET} %s\n" "$2" ;;
        *)    printf "    ${T_RED}✗${T_RESET} %s\n" "$2" ;;
    esac
}

check_health() {
    ui_draw_header_mini "Health Check"
    
    if wg_is_up; then health_line ok "WireGuard interface wg0 is up"
    else health_line fail "WireGuard interface wg0 is down"; fi
    
    if [[ "$(cat /proc/sys/net/ipv4/ip_forward 2>/dev/null)" == "1" ]]; then health_line ok "IP forwarding is on"
    else health_line fail "IP forwarding is off: clients have no internet access"; fi
    
    if nft list table ip samnet-nat 2>/dev/null | grep -q masquerade; then health_line ok "Firewall NAT rules are loaded"
    else health_line fail "Firewall NAT rules are missing: clients have no internet access"; fi
    
    if [[ "$(db_query 'PRAGMA quick_check;' 2>/dev/null)" == "ok" ]]; then health_line ok "Database is readable"
    else health_line fail "Database is missing or damaged"; fi
    
    # The VPN works without the API, so a missing API is only a warning.
    if ! docker ps &>/dev/null; then
        health_line warn "Docker is not running (only needed for the API and Web UI)"
    elif ! docker ps --format '{{.Names}}' | grep -qx samnet-wg-api; then
        health_line warn "API container is not running"
    elif curl -sf --max-time 3 "$(get_api_url)/health/ready" &>/dev/null; then
        health_line ok "API is running and ready"
    else
        health_line fail "API container runs but does not answer (docker logs samnet-wg-api)"
    fi
    
    if [[ "$(db_get_config web_ui_enabled 2>/dev/null)" == "true" ]]; then
        if docker ps --format '{{.Names}}' 2>/dev/null | grep -qx samnet-wg-ui; then health_line ok "Web UI container is running"
        else health_line warn "Web UI is enabled but its container is not running"; fi
    fi
    
    wait_key
}



# Uninstall Screen
screen_uninstall() {
    ui_draw_header_mini "Uninstall SamNet-WG"
    local rc=0
    full_uninstall || rc=$?
    # 0 = removed, 2 = removed with leftovers. This program is gone in both cases.
    if [[ $rc -ne 1 ]]; then
        wait_key "Press any key to exit..."
        cleanup_exit $rc
    fi
    stty -echo 2>/dev/null
    ui_hide_cursor
    wait_key
}

draw_main_menu() {
    local web="" online total off rule os
    rule="  ${T_GREEN}$(ui_repeat '─' $((TERM_COLS > 84 ? 78 : TERM_COLS - 4)))${T_RESET}"
    # The large logo only where the whole menu still fits below it.
    if (( TERM_ROWS >= 30 && TERM_COLS >= 80 )); then
        printf '%s' "${T_GREEN}${T_BOLD}"
        printf '%s\n' " ███████╗ █████╗ ███╗   ███╗███╗   ██╗███████╗████████╗   ██╗    ██╗ ██████╗ "
        printf '%s\n' " ██╔════╝██╔══██╗████╗ ████║████╗  ██║██╔════╝╚══██╔══╝   ██║    ██║██╔════╝ "
        printf '%s\n' " ███████╗███████║██╔████╔██║██╔██╗ ██║█████╗     ██║      ██║ █╗ ██║██║  ███╗"
        printf '%s\n' " ╚════██║██╔══██║██║╚██╔╝██║██║╚██╗██║██╔══╝     ██║      ██║███╗██║██║   ██║"
        printf '%s\n' " ███████║██║  ██║██║ ╚═╝ ██║██║ ╚████║███████╗   ██║      ╚███╔███╔╝╚██████╔╝"
        printf '%s\n' " ╚══════╝╚═╝  ╚═╝╚═╝     ╚═╝╚═╝  ╚═══╝╚══════╝   ╚═╝       ╚══╝╚══╝  ╚═════╝ "
        printf '%s' "$T_RESET"
        printf '%s\n' "  ${T_WHITE}v$SAMNET_VERSION${T_RESET} ${T_GRAY}│${T_RESET} ${T_MUTED}$TAGLINE${T_RESET}"
    else
        printf '%s\n' "    ${T_GREEN}${T_BOLD}▸ SAMNET-WG${T_RESET} ${T_GRAY}│${T_RESET} ${T_WHITE}v$SAMNET_VERSION${T_RESET}"
    fi
    printf '%s\n' "$rule"

    if [[ ! -f "$WG_CONF" ]]; then
        status_line "$T_YELLOW" "Not installed" "Choose 2 to set up the VPN server"
    else
        read -r online total off < <(scan_peers | awk -F'|' '{ n++; o += ($4 == "ONLINE"); d += ($4 == "DISABLED" || $4 == "OVER LIMIT") } END { print o+0, n+0, d+0 }')
        if wg_is_up; then status_line "$T_GREEN" "WIREGUARD" "up, $(get_listen_port)/udp   SUBNET: $(get_subnet_cidr)"
        else status_line "$T_RED" "WIREGUARD" "down   SUBNET: $(get_subnet_cidr)   Try 2, Repair"; fi
        status_line "$([[ $online -gt 0 ]] && echo "$T_GREEN" || echo "$T_GRAY")" "PEERS" "$total   $online online, $off disabled"
        if curl -sf --max-time 1 "$(get_api_url)/health/live" &>/dev/null; then
            [[ "$(db_get_config web_ui_enabled)" == "true" ]] && web="   WEB UI: ${T_CYAN}$(get_ui_url)${T_RESET}"
            status_line "$T_GREEN" "API" "running$web"
        elif api_is_deployed; then status_line "$T_RED" "API" "does not answer   Try 5, Logs"
        else status_line "$T_GRAY" "API" "not installed"; fi
    fi
    os=$(sed -n 's/^PRETTY_NAME="\(.*\)"/\1/p' /etc/os-release 2>/dev/null)
    os="$(hostname 2>/dev/null)  ${os:0:24}  Load $(cut -d' ' -f1 /proc/loadavg 2>/dev/null)  RAM $(get_mem_usage)  Disk $(df -P / 2>/dev/null | awk 'NR==2 {print $5}')"
    printf '%s\n' "      ${T_MUTED}${os:0:$((TERM_COLS - 7))}${T_RESET}"

    printf '%s\n\n' "$rule"
    menu_option "1" "STATUS DASHBOARD" "WireGuard, API and who is online"
    menu_option "2" "INSTALL / REPAIR" "Automatic or guided install, repair"
    menu_option "3" "PEER MANAGEMENT" "Create, limit, disable, QR codes, backup"
    menu_option "4" "SECURITY & ACCESS" "Firewall ports and rules, audit log"
    menu_option "5" "OBSERVABILITY" "Live traffic, health check, logs"
    menu_option "6" "ADVANCED TOOLS" "Diagnostics, DDNS, Web UI settings"
    menu_option "7" "DOCS / ABOUT SAMNET" "Version and file locations"
    menu_option "8" "UNINSTALL" "Remove SamNet-WG, with a backup first"
    menu_option "9" "CLIENT GUIDE" "Setup iOS, Android, Windows..."
    printf '\n%s\n' "$rule"
    printf '%s\n' "    ${T_MUTED}SHORTCUTS${T_RESET}  ${T_CYAN}↑ ↓ Enter${T_RESET} or ${T_CYAN}1-9${T_RESET}  ${T_CYAN}[P]${T_RESET} Command Palette  ${T_CYAN}[?]${T_RESET} Help  ${T_CYAN}[Q]${T_RESET} Quit"
}

main_menu() {
    while true; do
        ui_menu draw_main_menu
        case "$KEY" in
            1) screen_status ;;
            2) screen_install ;;
            3) screen_peers ;;
            4) screen_security ;;
            5) screen_observability ;;
            6) screen_advanced_v2 ;;
            7) show_about_screen ;;
            8) screen_uninstall ;;
            9) screen_client_guide ;;
            p|P|/) show_command_palette ;;
            \?|h|H) show_help_screen ;;
            [qQ]) cleanup_exit 0 ;;
        esac
    done
}

# ══════════════════════════════════════════════════════════════════════════════
# 11.5 CLIENT INSTALLATION GUIDE
# ══════════════════════════════════════════════════════════════════════════════

draw_client_guide() {
    ui_draw_header_mini "Client Installation Guide"
    printf "    Select your platform:\n\n"
    menu_option "1" "iOS (iPhone/iPad)" ""
    menu_option "2" "Android" ""
    menu_option "3" "Windows" ""
    menu_option "4" "macOS" ""
    menu_option "5" "Linux" ""
    printf "\n"
    menu_option "B" "Back" ""
    ui_menu_footer
}

screen_client_guide() {
    while true; do
        ui_menu draw_client_guide
        case "${KEY^^}" in
            1)
                ui_draw_header_mini "iOS Setup"
                printf "\n  ${C_BOLD}Step 1: Install WireGuard${C_RESET}\n"
                printf "  ─────────────────────────\n"
                printf "  • Open the App Store\n"
                printf "  • Search for ${C_WHITE}WireGuard${C_RESET}\n"
                printf "  • Tap ${C_CYAN}Get${C_RESET} to install\n\n"
                
                printf "  ${C_BOLD}Step 2: Import Configuration${C_RESET}\n"
                printf "  ─────────────────────────────\n"
                printf "  • Open WireGuard app\n"
                printf "  • Tap ${C_CYAN}+${C_RESET} → ${C_WHITE}Create from QR code${C_RESET}\n"
                printf "  • Scan the QR code from Peer Management > 9\n"
                printf "  • Give it a name (e.g., \"Home VPN\")\n\n"
                
                printf "  ${C_BOLD}Step 3: Connect${C_RESET}\n"
                printf "  ──────────────\n"
                printf "  • Toggle the switch to connect\n"
                printf "  • Allow VPN permissions when prompted\n"
                printf "  • ${C_GREEN}Done!${C_RESET} You're connected.\n\n"
                wait_key
                ;;
            2)
                ui_draw_header_mini "Android Setup"
                printf "\n  ${C_BOLD}Step 1: Install WireGuard${C_RESET}\n"
                printf "  ─────────────────────────\n"
                printf "  • Open Google Play Store\n"
                printf "  • Search for ${C_WHITE}WireGuard${C_RESET}\n"
                printf "  • Tap ${C_CYAN}Install${C_RESET}\n\n"
                
                printf "  ${C_BOLD}Step 2: Import Configuration${C_RESET}\n"
                printf "  ─────────────────────────────\n"
                printf "  • Open WireGuard app\n"
                printf "  • Tap ${C_CYAN}+${C_RESET} → ${C_WHITE}Scan from QR code${C_RESET}\n"
                printf "  • Scan the QR code from Peer Management > 9\n"
                printf "  • Name your tunnel\n\n"
                
                printf "  ${C_BOLD}Step 3: Connect${C_RESET}\n"
                printf "  ──────────────\n"
                printf "  • Tap the toggle to connect\n"
                printf "  • Accept VPN permission\n"
                printf "  • ${C_GREEN}Connected!${C_RESET}\n\n"
                wait_key
                ;;
            3)
                ui_draw_header_mini "Windows Setup"
                printf "\n  ${C_BOLD}Step 1: Download WireGuard${C_RESET}\n"
                printf "  ──────────────────────────\n"
                printf "  • Go to: ${C_CYAN}https://wireguard.com/install/${C_RESET}\n"
                printf "  • Download Windows installer\n"
                printf "  • Run the installer\n\n"
                
                printf "  ${C_BOLD}Step 2: Import Configuration${C_RESET}\n"
                printf "  ─────────────────────────────\n"
                printf "  • Copy your .conf file from the server ($CLIENT_DIR) or the Web UI\n"
                printf "  • Open WireGuard\n"
                printf "  • Click ${C_WHITE}Import tunnel(s) from file${C_RESET}\n"
                printf "  • Select your .conf file\n\n"
                
                printf "  ${C_BOLD}Step 3: Connect${C_RESET}\n"
                printf "  ──────────────\n"
                printf "  • Select your tunnel\n"
                printf "  • Click ${C_CYAN}Activate${C_RESET}\n"
                printf "  • ${C_GREEN}You're connected!${C_RESET}\n\n"
                wait_key
                ;;
            4)
                ui_draw_header_mini "macOS Setup"
                printf "\n  ${C_BOLD}Step 1: Install WireGuard${C_RESET}\n"
                printf "  ─────────────────────────\n"
                printf "  • Open the Mac App Store\n"
                printf "  • Search for ${C_WHITE}WireGuard${C_RESET}\n"
                printf "  • Click ${C_CYAN}Get${C_RESET} to install\n\n"
                
                printf "  ${C_BOLD}Step 2: Import Configuration${C_RESET}\n"
                printf "  ─────────────────────────────\n"
                printf "  • Click WireGuard icon in menu bar\n"
                printf "  • Select ${C_WHITE}Import Tunnel(s) from File...${C_RESET}\n"
                printf "  • Choose your downloaded .conf file\n\n"
                
                printf "  ${C_BOLD}Step 3: Connect${C_RESET}\n"
                printf "  ──────────────\n"
                printf "  • Click the WireGuard menu bar icon\n"
                printf "  • Click your tunnel name\n"
                printf "  • ${C_GREEN}Connected!${C_RESET}\n\n"
                wait_key
                ;;
            5)
                ui_draw_header_mini "Linux Setup"
                printf "\n  ${C_BOLD}Step 1: Install WireGuard${C_RESET}\n"
                printf "  ─────────────────────────\n"
                printf "  ${C_DIM}Ubuntu/Debian:${C_RESET}\n"
                printf "    ${C_WHITE}sudo apt install wireguard${C_RESET}\n\n"
                printf "  ${C_DIM}Fedora:${C_RESET}\n"
                printf "    ${C_WHITE}sudo dnf install wireguard-tools${C_RESET}\n\n"
                printf "  ${C_DIM}Arch:${C_RESET}\n"
                printf "    ${C_WHITE}sudo pacman -S wireguard-tools${C_RESET}\n\n"
                
                printf "  ${C_BOLD}Step 2: Import Configuration${C_RESET}\n"
                printf "  ─────────────────────────────\n"
                printf "  • Download your .conf file\n"
                printf "  • Copy to WireGuard config directory:\n"
                printf "    ${C_WHITE}sudo cp client.conf /etc/wireguard/${C_RESET}\n\n"
                
                printf "  ${C_BOLD}Step 3: Connect${C_RESET}\n"
                printf "  ──────────────\n"
                printf "  • ${C_WHITE}sudo wg-quick up client${C_RESET}\n"
                printf "  • To disconnect: ${C_WHITE}sudo wg-quick down client${C_RESET}\n"
                printf "  • ${C_GREEN}Done!${C_RESET}\n\n"
                wait_key
                ;;
            B|$'\x1b') return ;;
            Q) cleanup_exit 0 ;;
        esac
    done
}

# ══════════════════════════════════════════════════════════════════════════════
# 12. CLI & ENTRY POINT
# ══════════════════════════════════════════════════════════════════════════════

show_help() {
    cat << 'HELP'
SamNet-WG - Unified WireGuard Manager

USAGE:
    samnet [OPTION]            Without an option: start the menu
    samnet COMMAND [ARGS]

COMMANDS:
    peer list [--json]         List peers with status and usage
    peer add NAME [--ip X] [SETTINGS]
                               Create a peer
    peer set NAME SETTINGS     Change a peer
    peer show NAME             Print the client config
    peer qr NAME               Print the client config as QR code
    peer enable NAME           Allow a peer to connect
    peer disable NAME          Block a peer, keep its config
    peer rename NAME NEW       Rename a peer
    peer rotate NAME           New keys, the device needs the new config
    peer remove NAME           Delete a peer
    reconcile                  Bring files, database and WireGuard in step
    backup [FOLDER]            Write a full backup (default /root/samnet-backups)
    backup --auto on|off|status [N]
                               Daily backup, keeps the last N (default 7)
    restore FILE [--yes]       Restore a backup (--yes: do not ask)

PEER SETTINGS:
    --days N                   Delete the peer after N days (0 = never)
    --limit GB                 Block it after this much data (0 = no limit)
    --monthly, --total         The limit starts again on the 1st, or never
    --routes LIST              What the device sends through the VPN: all, vpn
                               or networks (vpn,192.168.1.0/24)
    --reset-usage              Count its data from 0 again (only "peer set")

OPTIONS:
    --zero-touch, -z           Install or repair without questions
    --install                  Same as --zero-touch
    --interactive, -i          Install with the step-by-step wizard
    --status                   Print status (exit code 1 if the VPN is down)
    --reset-password           Set a new random Web UI admin password
    --rebuild                  Rebuild the API and Web UI containers
    --update                   Update to the latest version
    --check-update             Show installed and latest version
    --check-expiry             Remove expired peers, apply data limits (cron)
    --uninstall                Remove SamNet-WG
    --no-color                 Disable colors (put it first)
    --version                  Show version
    --help, -h                 Show this help

Exit codes: 0 = done, 1 = failed or unknown argument.
HELP
}

print_status() {
    local rc=0
    echo "=== SamNet-WG Status ==="
    if wg_is_up; then echo "WireGuard:  ONLINE"; else echo "WireGuard:  OFFLINE"; rc=1; fi
    if [[ -f "$DB_PATH" ]]; then
        echo "Peers:      $(get_peer_count) ($(get_stale_peer_count) disabled)"
        echo "Firewall:   $(db_get_config firewall_mode) mode"
    else
        echo "Installed:  no"
    fi
    return $rc
}

cleanup_exit() {
    ui_exit_app
    printf "\n${C_DIM}Goodbye!${C_RESET}\n"
    exit "${1:-0}"
}

# Remove the iptables rules that carry our comment, live and in saved rule files.
remove_tagged_iptables() {
    local ipt table rule
    for ipt in iptables ip6tables; do
        command -v "$ipt" &>/dev/null || continue
        for table in filter nat; do
            while IFS= read -r rule; do
                # Printed by iptables itself, so splitting on spaces is safe here.
                # shellcheck disable=SC2086
                $ipt -t "$table" ${rule/#-A/-D} 2>/dev/null
            done < <($ipt -t "$table" -S 2>/dev/null | grep -E -- '^-A .*--comment "?samnet-wg"?( |$)' | tr -d '"')
        done
    done
    for rule in /etc/iptables/rules.v4 /etc/iptables/rules.v6; do
        if [[ -f "$rule" ]]; then sed -i -E '/--comment "?samnet-wg"?( |$)/d' "$rule"; fi
    done
}

# Removes what SamNet-WG created and nothing else. Returns 1 when nothing was done.
full_uninstall() {
    local answer ours=false port left=() f
    if wg_conf_is_ours; then ours=true; fi
    if [[ "$ours" == false && ! -d /var/lib/samnet-wg && ! -f "$INSTALL_DIR/samnet.sh" && ! -f "$INSTALL_DIR/samnet" ]]; then
        log_error "SamNet-WG is not installed here. Nothing was removed."
        return 1
    fi
    
    stty echo 2>/dev/null
    show_cursor
    echo ""
    echo "  ${T_RED}${T_BOLD}This removes SamNet-WG from this server:${T_RESET}"
    echo "    • all peers, client configs, the database and the server keys"
    [[ "$ours" == true ]] && echo "    • the WireGuard interface wg0 (every VPN connection ends)"
    echo "    • the SamNet firewall rules, services, containers and images"
    echo "    • its files in $INSTALL_DIR, /var/lib/samnet-wg and /etc/samnet"
    echo "  ${T_GREEN}Not touched:${T_RESET} other firewall rules, other containers, other WireGuard tunnels,"
    echo "    installed packages, and backups in $BACKUP_DIR"
    [[ "$ours" == false && -f "$WG_CONF" ]] && echo "    $WG_CONF was not made by SamNet-WG and stays too"
    echo ""
    
    if [[ -f "$DB_PATH" ]]; then
        read -r -p "  Create a backup first? [Y/n]: " answer || { echo ""; log_info "Cancelled."; return 1; }
        if [[ "${answer,,}" != n* ]]; then
            if backup_create; then
                log_success "Backup: $BACKUP_FILE"
            else
                log_error "Backup failed: $BACKUP_ERR"
                echo "  If you go on, the peers and keys are lost."
            fi
        fi
    fi
    read -r -p "  Type UNINSTALL to continue: " answer
    if [[ "$answer" != "UNINSTALL" ]]; then log_info "Cancelled. Nothing was removed."; return 1; fi
    echo ""
    
    # The SSH session may run through this VPN: finish even when it breaks.
    trap '' HUP
    port=$(get_listen_port)
    
    log_step "Containers and images"
    if command -v docker &>/dev/null; then
        # Our images carry the label project=samnet-wg; containers inherit it.
        docker ps -aq --filter label=project=samnet-wg | xargs -r docker rm -f >/dev/null
        docker rm -f samnet-wg-api samnet-wg-ui &>/dev/null
        docker images -q --filter label=project=samnet-wg | sort -u | xargs -r docker rmi -f >/dev/null
        docker network rm samnet-grid samnet-wg_default &>/dev/null
        [[ -n "$(docker ps -aq --filter name='^samnet-wg-(api|ui)$')" ]] && left+=("a samnet-wg container")
    fi
    
    log_step "Services and scheduled jobs"
    for f in samnet-wg-sync.path samnet-wg-sync.service samnet-firewall.service; do
        systemctl disable --now "$f" &>/dev/null
        rm -f "/etc/systemd/system/$f"
    done
    rm -f /etc/cron.d/samnet-wg /etc/cron.d/samnet-wg-certbot
    if crontab -l 2>/dev/null | grep -qE '/opt/samnet/|docker restart samnet-wg-ui'; then
        crontab -l | grep -vE '/opt/samnet/|docker restart samnet-wg-ui' | crontab -
    fi
    
    log_step "WireGuard"
    if [[ "$ours" == true ]]; then
        systemctl disable --now wg-quick@wg0 &>/dev/null
        if wg_is_up; then wg-quick down wg0 &>/dev/null; fi
        if wg_is_up; then left+=("the running interface wg0"); fi
        if [[ -f "$WG_CONF.before-samnet" ]]; then
            # This server had its own wg0 before. Its keys belong to that config.
            mv -f "$WG_CONF.before-samnet" "$WG_CONF"
            if [[ -f /etc/wireguard/privatekey.before-samnet ]]; then mv -f /etc/wireguard/privatekey.before-samnet /etc/wireguard/privatekey; fi
            log_info "Your WireGuard config from before the install is back in $WG_CONF (not started)."
        else
            # Only remove the key files when they belong to our config.
            if [[ "$(tr -d '[:space:]' 2>/dev/null < /etc/wireguard/privatekey)" == "$(conf_get "$WG_CONF" PrivateKey)" ]]; then
                rm -f /etc/wireguard/privatekey /etc/wireguard/publickey
            fi
            rm -f "$WG_CONF"
        fi
        rm -f "$WG_CONF.bak"
    fi
    rm -f /etc/wireguard/.reload_trigger "$WG_LOCK"
    
    log_step "Firewall rules"
    if [[ -x "$FW_UP_SCRIPT" ]]; then "$FW_UP_SCRIPT" down &>/dev/null; fi
    if command -v nft &>/dev/null; then
        for f in "inet samnet-filter" "ip samnet-nat" "ip6 samnet-nat6" "inet samnet-ports"; do
            # shellcheck disable=SC2086
            nft delete table $f 2>/dev/null
        done
    fi
    remove_tagged_iptables
    # Opened by the installer in external mode; only rules with our comment.
    if command -v ufw &>/dev/null && ufw show added 2>/dev/null | grep -qE "allow $port/udp.*samnet-wg"; then
        ufw delete allow "$port/udp" &>/dev/null
    fi
    # Opened in firewalld by the installer, only when firewalld decides about the ports.
    if firewall-cmd --state &>/dev/null; then
        for f in "" --permanent; do
            # shellcheck disable=SC2086
            firewall-cmd $f --zone=trusted --remove-interface=wg0 &>/dev/null
            # shellcheck disable=SC2086
            firewall-cmd $f --remove-port="$port/udp" &>/dev/null
        done
    fi
    if [[ -f /etc/nftables.conf ]]; then
        # v1.0.4 and older added an include line there.
        sed -i -e '/^# SamNet-WG VPN rules/d' -e '\|^include "/etc/samnet/samnet.nft"|d' /etc/nftables.conf
        if grep -q 'created by SamNet-WG' /etc/nftables.conf && ! grep -qE '^[[:space:]]*[^#[:space:]]' /etc/nftables.conf; then
            rm -f /etc/nftables.conf
        fi
    fi
    rm -rf /etc/samnet
    rm -f /etc/samnet-ports.nft /etc/sysctl.d/99-samnet.conf /etc/nftables.conf.samnet.bak /run/samnet-install.lock
    rm -rf /root/.samnet-snap.*
    
    log_step "Certificate and Docker settings"
    if [[ -d /etc/letsencrypt/live/samnet-wg ]] && command -v certbot &>/dev/null; then
        certbot delete --non-interactive --cert-name samnet-wg &>/dev/null
    fi
    rmdir /var/www/certbot 2>/dev/null
    # Older installers replaced this file.
    if [[ "$(tr -d '[:space:]' 2>/dev/null < /etc/docker/daemon.json)" == '{"dns":["8.8.8.8","1.1.1.1"]}' ]]; then
        if [[ -f /etc/docker/daemon.json.bak ]]; then mv -f /etc/docker/daemon.json.bak /etc/docker/daemon.json
        else rm -f /etc/docker/daemon.json; fi
        log_info "Docker's own DNS settings are back after the next: systemctl restart docker"
    fi
    
    log_step "Files"
    rm -rf /var/lib/samnet-wg /var/log/samnet-wg
    rm -f "$CRED_FILE" /tmp/samnet-diag-*.tar.gz
    if [[ "$(readlink /usr/local/bin/samnet 2>/dev/null)" == "$INSTALL_DIR/"* ]]; then rm -f /usr/local/bin/samnet; fi
    for f in .install.lock .git .github .gitattributes .gitignore LICENSE README.md tui.png docs install.sh samnet samnet.sh samnet.sh.new services tests webui.png clients credentials.txt; do
        rm -rf "${INSTALL_DIR:?}/$f"
    done
    if ! rmdir "$INSTALL_DIR" 2>/dev/null && [[ -d "$INSTALL_DIR" ]]; then
        log_info "$INSTALL_DIR has other files in it and was kept."
    fi
    systemctl daemon-reload &>/dev/null
    
    echo ""
    if [[ ${#left[@]} -gt 0 ]]; then
        log_error "Not everything could be removed: $(IFS=,; echo "${left[*]}")"
        return 2
    fi
    log_success "SamNet-WG is removed."
    if [[ -d "$BACKUP_DIR" ]]; then log_info "Backups are kept in $BACKUP_DIR"; fi
    log_info "The ports of this server are now only protected by your other firewall, if you have one."
}

# Build the images from scratch, then replace the containers. The old ones keep
# running until the new images exist.
rebuild_docker() {
    if [[ ! -d "$INSTALL_DIR/services" ]]; then
        log_error "$INSTALL_DIR/services is missing. Run the installer first: samnet --install"
        return 1
    fi
    build_images --no-cache || return 1
    start_api_container || return 1
    if [[ "$(db_get_config web_ui_enabled)" == "true" ]]; then start_ui_container || return 1; fi
    log_success "The containers were rebuilt."
}

# ══════════════════════════════════════════════════════════════════════════════
# 13. MAINTENANCE & BACKUP
# ══════════════════════════════════════════════════════════════════════════════

# ─── Backup ───────────────────────────────────────────────────────────────────
# Archive layout (the API's download has the same one):
#   wireguard/{wg0.conf,privatekey,publickey}  data/{samnet.db,master.key}
#   clients/*  firewall/samnet-ports.nft  VERSION

readonly BACKUP_DIR="/root/samnet-backups"
BACKUP_FILE=""   # archive written by the last backup_create
BACKUP_ERR=""    # why the last backup or restore step failed

# backup_create [DIR] [NAME_PREFIX]
backup_create() {
    BACKUP_ERR="" PEER_ERR=""
    with_lock _backup_create "${1:-$BACKUP_DIR}" "${2:-samnet-backup}" && return 0
    BACKUP_ERR="${BACKUP_ERR:-${PEER_ERR:-unknown error}}"
    return 1
}
_backup_create() {
    local dir="$1" out tmp
    BACKUP_FILE=""
    [[ -f "$DB_PATH" ]] || { BACKUP_ERR="There is no database to back up"; return 1; }
    if ! mkdir -p "$dir" || ! tmp=$(mktemp -d "$dir/.tmp.XXXXXX"); then BACKUP_ERR="Cannot write to $dir"; return 1; fi
    [[ "$dir" == "$BACKUP_DIR" ]] && chmod 700 "$dir"
    usage_collect
    out="$dir/$2-$(date +%Y%m%d-%H%M%S)"
    while [[ -e "$out.tar.gz" ]]; do out="${out}x"; done
    if BACKUP_ERR=$(umask 077; _backup_write "$tmp" "$out.tar.gz" 2>&1); then
        BACKUP_FILE="$out.tar.gz" BACKUP_ERR=""
    fi
    rm -rf "${tmp:?}"
    [[ -n "$BACKUP_FILE" ]]
}

# Runs in a subshell; prints the reason when it fails.
_backup_write() {
    local tmp="$1" out="$2" f
    mkdir -p "$tmp/s/wireguard" "$tmp/s/data" "$tmp/s/clients" "$tmp/s/firewall" || return 1

    if [[ -f "$WG_CONF" ]]; then cp "$WG_CONF" "$tmp/s/wireguard/wg0.conf" || return 1; fi
    if [[ -s /etc/wireguard/privatekey ]]; then cp /etc/wireguard/privatekey "$tmp/s/wireguard/privatekey" || return 1
    else conf_get "$WG_CONF" PrivateKey > "$tmp/s/wireguard/privatekey"; fi
    [[ -s "$tmp/s/wireguard/privatekey" ]] || { echo "The server's private key is missing"; return 1; }
    wg pubkey < "$tmp/s/wireguard/privatekey" > "$tmp/s/wireguard/publickey" || return 1

    # sqlite3 makes the copy: a plain cp would miss what is still in the -wal file.
    sqlite3 -batch -cmd ".timeout 10000" "$DB_PATH" ".backup '$tmp/s/data/samnet.db'" || return 1
    backup_db_check "$tmp/s/data/samnet.db" || return 1
    if [[ -f /var/lib/samnet-wg/master.key ]]; then cp /var/lib/samnet-wg/master.key "$tmp/s/data/" || return 1; fi

    for f in "$CLIENT_DIR"/*.conf "$CLIENT_DIR"/*.conf.*; do
        [[ -f "$f" ]] || continue
        cp "$f" "$tmp/s/clients/" || return 1
    done
    if [[ -f /etc/samnet-ports.nft ]]; then cp /etc/samnet-ports.nft "$tmp/s/firewall/" || return 1; fi
    echo "$SAMNET_VERSION" > "$tmp/s/VERSION" || return 1

    tar -czf "$tmp/a.tar.gz" -C "$tmp/s" . && tar -tzf "$tmp/a.tar.gz" >/dev/null && chmod 600 "$tmp/a.tar.gz" &&
        mv "$tmp/a.tar.gz" "$out"
}

# backup_db_check FILE: a complete, healthy SamNet database in one file.
backup_db_check() {
    [[ -s "$1" ]] || { echo "The database copy is empty"; return 1; }
    local r; r=$(sqlite3 -batch "$1" "PRAGMA journal_mode=DELETE; PRAGMA integrity_check; SELECT 'tables' || count(*) FROM sqlite_master WHERE type='table' AND name IN ('peers','system_config');" 2>&1)
    [[ "$r" == $'delete\nok\ntables2' ]] || { echo "The database is damaged: $(tail -n 1 <<< "$r")"; return 1; }
}

# ─── Daily backup ─────────────────────────────────────────────────────────────
# /etc/cron.d/samnet-wg calls "samnet backup --scheduled" once a day.

backup_auto_set() { # true|false [KEEP]
    [[ -z "${2:-}" ]] || db_set_config backup_keep "$2" || return 1
    db_set_config backup_auto "$1"
}

backup_keep() { local n; n=$(db_get_config backup_keep); [[ "$n" =~ ^[1-9][0-9]{0,2}$ ]] || n=7; echo "$n"; }

backup_auto_status() {
    local last
    if [[ "$(db_get_config backup_auto)" == "true" ]]; then
        log_info "Daily backup is on. The last $(backup_keep) are kept in $BACKUP_DIR"
    else
        log_info "Daily backup is off"
    fi
    last=$(find "$BACKUP_DIR" -maxdepth 1 -name 'auto-*.tar.gz' 2>/dev/null | sort | tail -n 1)
    [[ -z "$last" ]] || echo "    Newest: $last"
}

daily_backup_wizard() {
    ui_draw_header_mini "Daily Backup"
    backup_auto_status
    printf "\n    ${T_DIM}Written every night to %s on this server. Copy it to another\n    computer from time to time: a broken disk takes these copies with it.${T_RESET}\n\n" "$BACKUP_DIR"
    if [[ "$(db_get_config backup_auto)" == "true" ]]; then
        ui_confirm "Turn it off? Existing files stay." || return
        backup_auto_set false && log_success "Daily backup is off."
    else
        local n
        n=$(ui_prompt "How many to keep (1-999, Enter = $(backup_keep), q = cancel)")
        [[ "${n,,}" != q ]] || return
        if ! [[ "$n" =~ ^([1-9][0-9]{0,2})?$ ]]; then log_error "Enter a number from 1 to 999. Nothing was changed."; wait_key; return; fi
        backup_auto_set true "$n" && log_success "Daily backup is on."
    fi
    wait_key
}

# Old copies are deleted only after a new one was written, and never those made by hand.
backup_scheduled() {
    [[ "$(db_get_config backup_auto)" == "true" ]] || return 0
    if ! backup_create "$BACKUP_DIR" auto; then
        log_error "Daily backup failed: $BACKUP_ERR"
        audit_log "BACKUP_FAILED" "auto" "$BACKUP_ERR"
        return 1
    fi
    local f
    while IFS= read -r f; do rm -f "${f:?}"; done < <(find "$BACKUP_DIR" -maxdepth 1 -type f -name 'auto-[0-9]*.tar.gz' | sort -r | tail -n +"$(( $(backup_keep) + 1 ))")
}

create_backup_wizard() {
    ui_draw_header_mini "Create Backup"
    
    log_info "The backup contains the server keys, wg0.conf, the database, all client"
    echo "      configs and the open-port list. After a restore your devices connect"
    echo "      again without new QR codes."
    echo ""
    
    if ! confirm "Create backup now?"; then return; fi
    
    if backup_create; then
        log_success "Backup created: $BACKUP_FILE"
        echo ""
        echo "    ${T_YELLOW}It contains private keys. Copy it to another computer and keep it safe.${T_RESET}"
    else
        log_error "Backup failed: $BACKUP_ERR"
    fi
    wait_key
}

# ─── Restore ──────────────────────────────────────────────────────────────────

# restore_open FILE DIR: unpack into DIR/s in the layout above and check everything.
# Nothing on the system is touched. Prints the reason when it fails.
restore_open() {
    local file="$1" dir="$2/s" raw="$2/raw" f key
    umask 077
    [[ -f "$file" ]] || { echo "File not found: $file"; return 1; }
    gzip -t "$file" 2>/dev/null && tar -tzf "$file" &>/dev/null || { echo "The archive is damaged or incomplete"; return 1; }
    # Links and devices do not belong in a backup and could point outside of it.
    tar -tvzf "$file" | grep -qv '^[-d]' && { echo "The archive contains links or special files"; return 1; }
    mkdir -p "$raw" "$dir/wireguard" "$dir/data" "$dir/clients" "$dir/firewall"
    tar -xzf "$file" -C "$raw" --no-same-owner --no-same-permissions || { echo "The archive could not be unpacked"; return 1; }

    # v1.0.3 and the v1.0.4 Web UI put the files at the top level.
    for f in samnet.db master.key; do
        if [[ -f "$raw/data/$f" ]]; then mv "$raw/data/$f" "$dir/data/"
        elif [[ -f "$raw/$f" ]]; then mv "$raw/$f" "$dir/data/"; fi
    done
    for f in wg0.conf privatekey; do
        if [[ -f "$raw/wireguard/$f" ]]; then mv "$raw/wireguard/$f" "$dir/wireguard/"
        elif [[ -f "$raw/$f" ]]; then mv "$raw/$f" "$dir/wireguard/"; fi
    done
    for f in "$raw"/clients/*.conf "$raw"/clients/*.conf.*; do
        if [[ -f "$f" ]]; then mv "$f" "$dir/clients/"; fi
    done
    if [[ -f "$raw/firewall/samnet-ports.nft" ]]; then mv "$raw/firewall/samnet-ports.nft" "$dir/firewall/"; fi

    [[ -f "$dir/data/samnet.db" ]] || { echo "This is not a SamNet-WG backup (no database in it)"; return 1; }
    backup_db_check "$dir/data/samnet.db" || return 1
    if [[ -f "$dir/data/master.key" && $(stat -c %s "$dir/data/master.key") -ne 32 ]]; then
        echo "The master key in the backup is damaged"; return 1
    fi
    # The key that was really in use is the one in wg0.conf.
    key=$(conf_get "$dir/wireguard/wg0.conf" PrivateKey)
    [[ -z "$key" ]] && key=$(tr -d '[:space:]' 2>/dev/null < "$dir/wireguard/privatekey")
    wg pubkey <<< "$key" > "$dir/wireguard/publickey" 2>/dev/null || { echo "The server's private key is missing or damaged"; return 1; }
    echo "$key" > "$dir/wireguard/privatekey"
}

# Settings that belong to this machine, not to the backup.
readonly RESTORE_KEEP_KEYS="firewall_mode wan_ip api_port api_listen web_ui_enabled web_ui_mode ssl_enabled ssl_domain"

restore_stop() {
    if docker ps --format '{{.Names}}' 2>/dev/null | grep -qx samnet-wg-api; then
        docker stop -t 20 samnet-wg-api >/dev/null || { BACKUP_ERR="The API container could not be stopped"; return 1; }
    fi
    systemctl stop wg-quick@wg0 2>/dev/null
    if wg_is_up; then wg-quick down wg0 &>/dev/null; fi
    if wg_is_up; then BACKUP_ERR="WireGuard could not be stopped"; return 1; fi
}

# restore_save DIR: plain copies of the current state, for the way back.
# Only valid while the API and WireGuard are stopped.
restore_save() {
    local d
    mkdir -p "$1/data" "$1/wireguard" "$1/clients" && cp -a "$DB_PATH"* /var/lib/samnet-wg/master.key "$1/data/" 2>/dev/null
    for d in wg0.conf privatekey publickey; do
        if [[ -f "/etc/wireguard/$d" ]]; then cp -a "/etc/wireguard/$d" "$1/wireguard/" || return 1; fi
    done
    if [[ -d "$CLIENT_DIR" ]]; then cp -a "$CLIENT_DIR/." "$1/clients/" || return 1; fi
    if [[ -f /etc/samnet-ports.nft ]]; then cp -a /etc/samnet-ports.nft "$1/samnet-ports.nft" || return 1; fi
    [[ ! -f "$DB_PATH" || -f "$1/data/samnet.db" ]]
}

# restore_put DIR: replace the state files. The folders themselves stay, because
# the API container has them mounted.
restore_put() {
    local src="$1"
    mkdir -p /var/lib/samnet-wg /etc/wireguard "$CLIENT_DIR" && chmod 700 /var/lib/samnet-wg /etc/wireguard "$CLIENT_DIR" || return 1
    # Old -wal/-shm files would be replayed over the restored database.
    rm -f "$DB_PATH" "$DB_PATH-wal" "$DB_PATH-shm" "$DB_PATH-journal"
    if [[ -f "$src/data/samnet.db" ]]; then cp -a "$src"/data/samnet.db* /var/lib/samnet-wg/ || return 1; fi
    if [[ -f "$src/data/master.key" ]]; then cp -a "$src/data/master.key" /var/lib/samnet-wg/ || return 1; fi
    rm -f "$WG_CONF"
    cp -a "$src/wireguard/." /etc/wireguard/ || return 1
    rm -f "${CLIENT_DIR:?}"/*.conf "${CLIENT_DIR:?}"/*.conf.*
    cp -a "$src/clients/." "$CLIENT_DIR/"
}

# restore_ports FILE: open the ports from the saved list that are not open here.
# The rules themselves are built on this machine, so its own SSH port stays open.
restore_ports() {
    [[ -f "$1" && "$(db_get_config firewall_mode)" == "samnet" ]] || return 0
    local proto port label
    while IFS='|' read -r proto port label; do
        add_firewall_port "$port" "$proto" "$label" >/dev/null || log_warn "Port $port/$proto could not be opened again"
    done < <(sed -nE 's/^[[:space:]]*(tcp|udp) dport ([0-9]+) accept( comment "([^"]*)")?.*/\1|\2|\4/p' "$1" |
             awk -F'|' '$3 !~ /^(wireguard-vpn|sshd-port|ssh|web-ui)$/ && !seen[$1 $2]++ { print $1 "|" $2 "|" ($3 == "" ? "restored" : $3) }')
}

# Load what is on disk and start everything. Fails when the VPN does not come up.
restore_start() {
    local want live
    ensure_db_init && reconcile_db_with_files && write_wg_conf || { BACKUP_ERR="${PEER_ERR:-The restored data could not be loaded}"; return 1; }
    if declare -F ensure_system_integration >/dev/null; then ensure_system_integration; fi
    apply_firewall || log_warn "The firewall rules could not be applied. Run: samnet --install"
    ensure_wg_up || { BACKUP_ERR="WireGuard did not start"; return 1; }
    want=$(db_query "SELECT count(*) FROM peers WHERE COALESCE(disabled,0)=0;")
    live=$(wg show wg0 peers 2>/dev/null | grep -c .)
    if ! wg_is_up || (( live < want )); then BACKUP_ERR="WireGuard started with $live of $want peers"; return 1; fi
}

restore_start_api() {
    docker inspect samnet-wg-api &>/dev/null || return 0
    local i
    docker start samnet-wg-api >/dev/null 2>&1
    for (( i = 0; i < 30; i++ )); do
        if curl -sf --max-time 2 "$(get_api_url)/health/ready" &>/dev/null; then
            # Peers without a client file get it back now: the API can decrypt their keys.
            reconcile_db_with_files
            return 0
        fi
        sleep 1
    done
    log_warn "The VPN is restored, but the API does not answer. Check: docker logs samnet-wg-api"
}

# restore_backup FILE: replace the current state. On failure the old state comes back.
restore_backup() {
    BACKUP_ERR="" PEER_ERR=""
    local tmp rc
    tmp=$(mktemp -d /var/tmp/samnet-restore.XXXXXX) || { BACKUP_ERR="Cannot create a temporary folder"; return 1; }
    log_step "Checking the archive..."
    if BACKUP_ERR=$(restore_open "$1" "$tmp" 2>&1); then
        BACKUP_ERR=""
        # A lost SSH connection (it may run through this VPN) must not stop the restore half way.
        ( trap '' HUP INT TERM; with_lock _restore_backup "$tmp" || { log_error "${BACKUP_ERR:-$PEER_ERR}"; exit 1; } )
        rc=$?
        [[ $rc -eq 0 ]] && restore_start_api
    else
        log_error "$BACKUP_ERR"; log_info "Nothing was changed."
        rc=1
    fi
    rm -rf "${tmp:?}"
    return $rc
}
_restore_backup() {
    local new="$1/s" old="$1/old" key value err sql="" had_wg=false had_api=false raw
    if wg_is_up; then had_wg=true; fi
    if docker ps --format '{{.Names}}' 2>/dev/null | grep -qx samnet-wg-api; then had_api=true; fi

    # Taken over before the change: these describe this machine.
    if [[ -f "$DB_PATH" ]]; then
        for key in $RESTORE_KEEP_KEYS; do
            value=$(db_get_config "$key" 2>/dev/null)
            [[ -n "$value" ]] && sql+="INSERT OR REPLACE INTO system_config (key,value) VALUES ('$key','$(sanitize_input "$value")');"
        done
        if _backup_create "$BACKUP_DIR" "before-restore"; then
            log_success "Current state saved: $BACKUP_FILE"
        else
            log_warn "The current database cannot be backed up normally ($BACKUP_ERR). Saving its files as they are."
            raw=yes; BACKUP_ERR=""
        fi
    fi

    log_step "Stopping the API and WireGuard..."
    if ! restore_stop || ! ( umask 077; restore_save "$old" ); then
        err="${BACKUP_ERR:-The current state could not be saved}"
        [[ "$had_wg" == true ]] && systemctl start wg-quick@wg0 2>/dev/null
        [[ "$had_api" == true ]] && docker start samnet-wg-api &>/dev/null
        BACKUP_ERR="$err. Nothing was changed."
        return 1
    fi
    if [[ -n "${raw:-}" ]]; then
        raw="$BACKUP_DIR/before-restore-raw-$(date +%Y%m%d-%H%M%S).tar.gz"
        ( umask 077; mkdir -p "$BACKUP_DIR"; tar -czf "$raw" -C "$old" . ) && log_info "Saved: $raw"
    fi

    log_step "Restoring..."
    # The subshell keeps a fatal error in there from ending the restore without the way back.
    err=$(
        exec 3>&1 >&2
        if [[ -n "$sql" ]] && ! sqlite3 -batch -bail "$new/data/samnet.db" "BEGIN; $sql COMMIT;"; then echo "The backup's database cannot be written" >&3; exit 1; fi
        restore_put "$new" || { echo "The files could not be copied" >&3; exit 1; }
        restore_start || { echo "$BACKUP_ERR" >&3; exit 1; }
        restore_ports "$new/firewall/samnet-ports.nft"
    ) && { audit_log "BACKUP_RESTORED" "system"; return 0; }

    log_warn "Restore failed: ${err:-unknown error}"
    if [[ ! -f "$old/data/samnet.db" ]]; then
        BACKUP_ERR="There was no earlier installation to go back to. Run: samnet --install"
        return 1
    fi
    log_step "Going back to the previous state..."
    if ( restore_stop; restore_put "$old" && restore_start ) >&2; then
        BACKUP_ERR="The backup was not restored. Your previous state is active again."
    else
        BACKUP_ERR="The previous state could not be started either. It is saved in $BACKUP_DIR."
    fi
    [[ "$had_api" == true ]] && docker start samnet-wg-api &>/dev/null
    return 1
}

# restore_report: what the user still has to know after a restore.
restore_report() {
    local here there f
    log_success "Restore complete: $(get_peer_count) peers, WireGuard on UDP port $(get_listen_port)."
    here=$(get_endpoint_host 2>/dev/null)
    for f in "$CLIENT_DIR"/*.conf; do
        [[ -f "$f" ]] && there=$(conf_get "$f" Endpoint) && break
    done
    if [[ -n "${there:-}" && "$there" != "$here:$(get_listen_port)" ]]; then
        log_warn "Your devices dial $there, this server is $here:$(get_listen_port)."
        echo "      If the server moved, point that name to it or change the Endpoint on each device."
    fi
}

restore_backup_wizard() {
    ui_draw_header_mini "Restore Backup"
    
    echo "    This replaces the current peers, keys and settings with those of the backup."
    echo "    The current state is saved first."
    echo ""
    
    local files=() f idx
    for f in "$BACKUP_DIR"/*.tar.gz; do [[ -f "$f" ]] && files+=("$f"); done
    if [[ ${#files[@]} -eq 0 ]]; then
        log_warn "No backups found in $BACKUP_DIR"
        echo "    Copy a backup file (.tar.gz) to that folder to restore it."
        wait_key
        return
    fi
    
    for idx in "${!files[@]}"; do
        printf "    ${T_GREEN}[%d]${T_RESET} %s\n" "$((idx + 1))" "$(basename "${files[$idx]}")"
    done
    echo ""
    idx=$(pick_index "${#files[@]}") || return
    
    echo ""
    log_warn "The VPN stops for a moment. Connected devices reconnect by themselves."
    if ! confirm "Restore $(basename "${files[$idx]}")?"; then return; fi
    echo ""
    if restore_backup "${files[$idx]}"; then restore_report; fi
    wait_key
}

draw_maintenance() {
    ui_draw_header_mini "Maintenance & Backup"

    menu_option "1" "Create Backup" "Keys, database, client configs, open ports"
    menu_option "2" "Restore Backup" "From a .tar.gz file in $BACKUP_DIR"
    menu_option "3" "Daily Backup" "$([[ "$(db_get_config backup_auto)" == true ]] && echo "On, keeps the last $(backup_keep)" || echo "Off")"
    printf "\n"
    menu_option "B" "Back" ""
    ui_menu_footer
}

screen_maintenance() {
    while true; do
        ui_menu draw_maintenance
        case "$KEY" in
            1) create_backup_wizard ;;
            2) restore_backup_wizard ;;
            3) daily_backup_wizard ;;
            q|Q) cleanup_exit 0 ;;
            b|B|$'\x1b') return ;;
        esac
    done
}

cli_backup() {
    case "${1:-}" in
        --auto) shift; cli_backup_auto "$@"; return ;;
        --scheduled) cli_ready; backup_scheduled; return ;;
    esac
    [[ $# -le 1 && "${1:-}" != -* ]] || { cli_usage "Usage: samnet backup [FOLDER]"; return 1; }
    cli_ready
    backup_create "${1:-}" || { log_error "Backup failed: $BACKUP_ERR"; return 1; }
    log_success "Backup created (contains private keys, keep it safe):" >&2
    echo "$BACKUP_FILE"
}

cli_backup_auto() {
    local keep="${2:-}"
    [[ "${1:-}" =~ ^(on|off|status)$ && $# -le 2 && "$keep" =~ ^([1-9][0-9]{0,2})?$ ]] || { cli_usage "Usage: samnet backup --auto on|off|status [HOW MANY TO KEEP, 1-999]"; return 1; }
    cli_ready
    case "$1" in
        on)  backup_auto_set true "$keep" || { log_error "The setting was not saved"; return 1; } ;;
        off) backup_auto_set false "$keep" || { log_error "The setting was not saved"; return 1; } ;;
    esac
    backup_auto_status
}

cli_restore() {
    local file="" yes=false
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --yes|-y) yes=true ;;
            -*) cli_usage "Unknown argument: $1"; return 1 ;;
            *) [[ -z "$file" ]] || { cli_usage "Only one file can be restored"; return 1; }; file="$1" ;;
        esac
        shift
    done
    [[ -n "$file" ]] || { cli_usage "Usage: samnet restore FILE [--yes]"; return 1; }
    init_colors; check_root
    command -v wg &>/dev/null && command -v sqlite3 &>/dev/null || { log_error "Install SamNet-WG first: samnet --install"; return 1; }
    if [[ "$yes" != true ]]; then
        ui_confirm "Replace the current peers, keys and settings with $(basename "$file")?" || { log_info "Cancelled. Nothing was changed."; return 1; }
    fi
    restore_backup "$file" && restore_report
}

# ─── Command line: peer, reconcile, backup, restore ──────────────────────────

cli_ready() {
    init_colors; check_root
    if [[ ! -f "$DB_PATH" || ! -f "$WG_CONF" ]] || ! command -v wg &>/dev/null; then
        log_error "SamNet-WG is not installed here. Run: samnet --install"
        exit 1
    fi
    ensure_db_init >&2
}

cli_usage() { log_error "$1"; echo "    See: samnet --help" >&2; return 1; }

# One row per peer. Handshakes come from the interface, the rest from the database.
# cli_peer_query SELECT_LIST: runs over columns name, address, public_key, status, rx, tx, limit_gb, limit_period, routes, expires_at, handshake
cli_peer_query() {
    local live
    usage_collect
    live=$(wg show wg0 latest-handshakes 2>/dev/null | awk '$1 ~ /^[A-Za-z0-9+\/]+=$/ && $2 ~ /^[0-9]+$/ { printf ",(\x27%s\x27,%s)", $1, $2 }')
    db_query "WITH h(k,t) AS (VALUES('',0)$live),
        p AS (SELECT name, CASE WHEN instr(allowed_ips,'/')>0 THEN substr(allowed_ips,1,instr(allowed_ips,'/')-1) ELSE allowed_ips END AS address, public_key,
            CASE WHEN COALESCE(disabled,0)=1 AND disabled_reason='limit' THEN 'OVER LIMIT' WHEN COALESCE(disabled,0)=1 THEN 'DISABLED'
                 WHEN strftime('%s','now')-COALESCE(h.t,0)<180 THEN 'ONLINE' ELSE 'IDLE' END AS status,
            COALESCE(total_rx_bytes,0) AS rx, COALESCE(total_tx_bytes,0) AS tx, COALESCE(data_limit_gb,0) AS limit_gb, COALESCE(limit_period,'total') AS limit_period, COALESCE(client_routes,'') AS routes, expires_at, NULLIF(h.t,0) AS handshake
            FROM peers LEFT JOIN h ON h.k=public_key ORDER BY name)
        SELECT $1 FROM p;"
}

cli_peer_list() {
    local out
    if [[ "${1:-}" == "--json" ]]; then
        out=$(cli_peer_query "json_group_array(json_object('name',name,'address',address,'public_key',public_key,'status',status,'rx_bytes',rx,'tx_bytes',tx,'limit_gb',limit_gb,'limit_period',limit_period,'routes',routes,'expires_at',expires_at,'last_handshake',handshake))") || return 1
        echo "$out"
        return
    fi
    [[ $# -eq 0 ]] || { cli_usage "Unknown argument: $1"; return 1; }
    out=$(cli_peer_query "name, address, status, printf('%.2f GB',(rx+tx)/1073741824.0), CASE WHEN limit_gb>0 THEN limit_gb||' GB'||CASE WHEN limit_period='monthly' THEN '/mo' ELSE '' END ELSE '-' END, CASE WHEN expires_at>0 THEN datetime(expires_at,'unixepoch','localtime') ELSE '-' END") || return 1
    { echo "NAME|ADDRESS|STATUS|USED|LIMIT|EXPIRES"; [[ -z "$out" ]] || printf '%s\n' "$out"; } |
        awk -F'|' '{ printf "%-24s %-16s %-11s %12s %10s  %s\n", $1, $2, $3, $4, $5, $6 }'
}

# Reads the peer settings into the caller's variables. Unset ones stay empty.
cli_peer_options() {
    ip="" days="" limit="" period="" routes="" reset="" # variables of the caller
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --monthly) period=monthly; shift; continue ;;
            --total) period=total; shift; continue ;;
            --reset-usage) reset=1; shift; continue ;;
            --ip|--days|--limit|--routes) [[ -n "${2:-}" ]] || { cli_usage "$1 needs a value"; return 1; } ;;
            *) cli_usage "Unknown argument: $1"; return 1 ;;
        esac
        printf -v "${1#--}" '%s' "$2"
        shift 2
    done
    [[ "$days" =~ ^([0-9]{1,4})?$ ]] && (( 10#${days:-0} <= 3650 )) || { cli_usage "--days must be a whole number from 0 to 3650"; return 1; }
    [[ "$limit" =~ ^([0-9]{1,6})?$ ]] || { cli_usage "--limit must be a whole number of GB"; return 1; }
    if [[ -n "$routes" && "$routes" != all ]] && ! normalize_routes "$routes" >/dev/null; then
        cli_usage "--routes must be all, vpn, or networks like 192.168.1.0/24 with commas between them"; return 1
    fi
}

cli_expiry() { if (( 10#${1:-0} > 0 )); then echo $(( $(date +%s) + 10#$1 * 86400 )); else echo 0; fi; }

cli_peer_add() {
    local name="${1:-}" ip days limit period routes reset
    [[ -n "$name" && "$name" != -* ]] || { cli_usage "Usage: samnet peer add NAME [--ip X] [SETTINGS]"; return 1; }
    shift
    cli_peer_options "$@" || return 1
    [[ -z "$reset" ]] || { cli_usage "--reset-usage is for: samnet peer set"; return 1; }
    [[ "$routes" != all ]] || routes=""
    peer_add_core "$name" "$ip" "$(cli_expiry "$days")" "${limit:-0}" "${period:-total}" "$routes" || { log_error "Peer '$name' was not created: $PEER_ERR"; return 1; }
    log_success "Peer '$name' created with address $PEER_IP"
    echo "    Config: $CLIENT_DIR/$name.conf   QR code: samnet peer qr $name"
}

cli_peer_set() {
    local name="$1" ip days limit period routes reset rc=0
    shift
    [[ $# -gt 0 ]] || { cli_usage "Usage: samnet peer set NAME SETTINGS"; return 1; }
    cli_peer_options "$@" || return 1
    [[ -z "$ip" ]] || { cli_usage "The address of a peer cannot be changed"; return 1; }
    if [[ -n "$limit$period" ]]; then
        [[ -n "$limit" ]] || limit=$(db_query "SELECT COALESCE(data_limit_gb,0) FROM peers WHERE name='$(sanitize_input "$name")';")
        peer_set_limit "$name" "$limit" "$period" || rc=1
    fi
    if [[ $rc -eq 0 && -n "$reset" ]]; then peer_usage_reset "$name" || rc=1; fi
    if [[ $rc -eq 0 && -n "$days" ]]; then peer_set_expiry "$name" "$(cli_expiry "$days")" || rc=1; fi
    if [[ $rc -eq 0 && -n "$routes" ]]; then
        [[ "$routes" != all ]] || routes=""
        peer_set_routes "$name" "$routes" || rc=1
        [[ $rc -ne 0 ]] || log_info "The device needs the new config: samnet peer qr $name"
    fi
    [[ $rc -eq 0 ]] || { log_error "Peer '$name' was not changed completely: $PEER_ERR"; return 1; }
    log_success "Peer '$name' changed"
}

cli_peer() {
    local action="${1:-}" name="${2:-}"
    [[ $# -gt 0 ]] && shift
    case "$action" in
        list) cli_ready; cli_peer_list "$@"; return ;;
        add)  cli_ready; cli_peer_add "$@"; return ;;
        set|rename) ;;
        show|qr|enable|disable|remove|rotate) [[ $# -eq 1 ]] || { cli_usage "Usage: samnet peer $action NAME"; return 1; } ;;
        *) cli_usage "Usage: samnet peer list|add|set|show|qr|enable|disable|rename|rotate|remove"; return 1 ;;
    esac
    [[ -n "$name" && "$name" != */* && "$name" != -* ]] || { cli_usage "Usage: samnet peer $action NAME"; return 1; }
    cli_ready
    peer_exists "$name" || { log_error "Peer '$name' not found"; return 1; }
    case "$action" in
        set) shift; cli_peer_set "$name" "$@" ;;
        rename)
            [[ $# -eq 2 ]] || { cli_usage "Usage: samnet peer rename NAME NEW"; return 1; }
            peer_rename_core "$name" "$2" || { log_error "Peer '$name' was not renamed: $PEER_ERR"; return 1; }
            log_success "Peer '$name' is now '$2'" ;;
        rotate)
            peer_rotate_core "$name" || { log_error "Peer '$name' was not changed: $PEER_ERR"; return 1; }
            log_success "Peer '$name' has new keys. The device needs the new config: samnet peer qr $name" ;;
        show|qr)
            if [[ ! -s "$CLIENT_DIR/$name.conf" ]]; then
                log_error "The config of '$name' is not stored on this server"
                return 1
            fi
            if [[ "$action" == "show" ]]; then cat "$CLIENT_DIR/$name.conf"
            else qrencode -t ansiutf8 < "$CLIENT_DIR/$name.conf"; fi ;;
        enable|disable)
            local on=1; [[ "$action" == "disable" ]] && on=0
            peer_set_enabled "$name" "$on" || { log_error "Peer '$name' was not changed: $PEER_ERR"; return 1; }
            log_success "Peer '$name' ${action}d" ;;
        remove) remove_peer_core "$name" ;;
    esac
}

cli_reconcile() {
    PEER_ERR=""
    if reconcile_db_with_files && write_wg_conf && wg_apply; then
        log_success "Files, database and WireGuard are in step ($(get_peer_count) peers)"
        wg_is_up || log_warn "WireGuard is not running. Start it with: systemctl start wg-quick@wg0"
        return 0
    fi
    log_error "Reconcile failed: ${PEER_ERR:-unknown error}"
    return 1
}


# New random password for the Web UI admin. Also lifts a lockout and ends all sessions.
# "save" also keeps it in CRED_FILE: the output of an unattended install is easily lost.
reset_admin_password() {
    local pass
    if ! docker ps --format '{{.Names}}' 2>/dev/null | grep -qx samnet-wg-api; then
        log_error "The API container is not running. Try: samnet --rebuild"
        return 1
    fi
    pass=$(openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | cut -c 1-16)
    if [[ ${#pass} -ne 16 ]] || ! docker exec samnet-wg-api /home/samnet/api -create-admin admin -password "$pass" &>/dev/null; then
        log_error "The password was not changed. See: docker logs samnet-wg-api"
        return 1
    fi
    rm -f "$CRED_FILE"   # holds the old password
    if [[ "${1:-}" == "save" ]]; then
        ( umask 077; printf 'User: admin\nPassword: %s\n' "$pass" > "$CRED_FILE" ) || log_warn "Could not write $CRED_FILE. Note the password now."
    fi
    log_success "New Web UI login:"
    echo "    User:     admin"
    echo "    Password: $pass"
}

main() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --help|-h) show_help; exit 0 ;;
            --version) echo "SamNet v$SAMNET_VERSION"; exit 0 ;;
            --no-color) NOCOLOR=true; shift ;;
            --zero-touch|-z|--install) init_colors; check_root; ensure_early_dependencies; do_install; exit $? ;;
            --interactive|-i) init_colors; check_root; ensure_early_dependencies; INTERACTIVE=true; do_install; exit $? ;;
            --status) init_colors; check_root; print_status; exit $? ;;
            --uninstall) init_colors; check_root; full_uninstall; exit $? ;;
            --rebuild) init_colors; check_root; rebuild_docker; exit $? ;;
            --reset-password) init_colors; check_root; reset_admin_password; exit $? ;;
            --update) init_colors; check_root; do_update; exit $? ;;
            --check-update)
                local v; v=$(get_remote_version)
                [[ -n "$v" ]] || { echo "Could not read the latest version" >&2; exit 1; }
                echo "Latest: v$v | Installed: v$SAMNET_VERSION"; exit 0 ;;
            check_expiry|--check-expiry) cli_ready; check_expiry; check_limits; exit 0 ;;
            peer) shift; cli_peer "$@"; exit $? ;;
            reconcile)
                [[ $# -eq 1 ]] || { cli_usage "Unknown argument: $2"; exit 1; }
                cli_ready; cli_reconcile; exit $? ;;
            backup) shift; cli_backup "$@"; exit $? ;;
            restore) shift; cli_restore "$@"; exit $? ;;
            *) cli_usage "Unknown argument: $1"; exit 1 ;;
        esac
    done
    
    init_colors
    if [[ ! -t 0 ]]; then
        log_error "The menu needs a terminal. For scripts, see: samnet --help"
        exit 1
    fi
    check_root
    get_term_size
    
    # Check and install dependencies BEFORE showing the TUI
    ensure_early_dependencies || true
    
    # ensure_db_init ends the program on a damaged database, so offer the repair first.
    if [[ "$(db_health)" == "corrupt" ]]; then
        log_error "The database is damaged. The VPN keeps running, but peers cannot be managed."
        run_repair_wizard
        [[ "$(db_health)" != "corrupt" ]] || exit 1
    fi
    ensure_db_init || true
    reconcile_db_with_files || true
    
    acquire_session_lock || true

    
    # Show startup status check
    echo ""
    echo "${T_CYAN}${T_BOLD}SamNet-WG${T_RESET} v${SAMNET_VERSION}"
    echo "${T_DIM}────────────────────────────────────${T_RESET}"
    echo ""
    
    # Quick health check before TUI
    echo "Checking system status..."
    echo ""
    
    if wg_is_up; then
        echo "  ${T_GREEN}●${T_RESET} WireGuard     ${T_GREEN}ONLINE${T_RESET}"
    else
        echo "  ${T_RED}●${T_RESET} WireGuard     ${T_DIM}offline${T_RESET}"
    fi
    
    # Docker status
    if docker ps &>/dev/null; then
        echo "  ${T_GREEN}●${T_RESET} Docker Engine ${T_GREEN}running${T_RESET}"
    else
        echo "  ${T_RED}●${T_RESET} Docker Engine ${T_DIM}not running${T_RESET}"
    fi
    
    # API status
    if docker ps --format '{{.Names}}' 2>/dev/null | grep -qE "samnet(-wg)?-api"; then
        if curl -sf --max-time 2 "$(get_api_url)/health/live" &>/dev/null; then
            echo "  ${T_GREEN}●${T_RESET} API          ${T_GREEN}healthy${T_RESET}"
        else
            echo "  ${T_YELLOW}●${T_RESET} API          ${T_YELLOW}starting...${T_RESET}"
        fi
    else
        echo "  ${T_DIM}●${T_RESET} API          ${T_DIM}not deployed${T_RESET}"
    fi
    
    # Check for updates (non-blocking, max 2s timeout)
    check_for_updates_silent 2>/dev/null &
    local update_pid=$!
    local waited=0
    while kill -0 $update_pid 2>/dev/null && [[ $waited -lt 4 ]]; do
        sleep 0.5
        ((waited++))
    done
    # Kill if still running after timeout
    kill $update_pid 2>/dev/null || true
    wait $update_pid 2>/dev/null || true
    
    echo ""
    echo "${T_DIM}Press any key to continue...${T_RESET}"
    read -rsn1
    
    # Enter full-screen app mode (alternate buffer)
    ui_enter_app
    
    # Always show main menu - installation is an option within it
    main_menu
}

# Tests source this file to call single functions.
if [[ -z "${BASH_SOURCE[0]:-}" || "${BASH_SOURCE[0]}" == "$0" ]]; then
    trap on_exit EXIT
    trap 'needs_refresh=true; get_term_size' SIGWINCH
    [[ -t 0 ]] && UI_STTY=$(stty -g 2>/dev/null)
    if [[ $# -eq 0 && $EUID -eq 0 ]]; then
        init_colors
        post_update; rc=$?
        [[ -n "${SAMNET_POST_UPDATE:-}" ]] && exit $rc
    fi
    main "$@"
fi
